'use strict';
/**
 * Client. Owns URL state, fetches JSON, draws panels. It contains no data
 * constants and never invents a value: every number on screen came from
 * /api/*, and a missing value renders as an em dash or a gap.
 *
 * The range lives in the URL (?from=&to=&grain=&metric=), so any view is
 * shareable and reloadable, and a drag-zoom on a chart is just a navigation.
 */
(function () {
  const $ = (id) => document.getElementById(id);

  const PANELS = [
    {
      id: 'c-energy', unit: 'kcal', type: 'stacked',
      series: [
        { key: 'out.basal', kind: 'bar', color: '#c7b9f5' },
        { key: 'out.active', kind: 'bar', color: '#8fd3c7' },
        { key: 'intake.kcal', kind: 'line', color: '#60a5fa' },
      ],
    },
    {
      id: 'c-balance', unit: 'kcal', type: 'bar',
      series: [{ key: 'deficit', kind: 'bar', color: '#7fc4a8' }],
      refs: [{ key: 'target.planned_deficit', label: 'plan', color: '#8fd3c7' }],
    },
    {
      id: 'c-macros', unit: 'g', type: 'stacked',
      series: [
        { key: 'intake.c', kind: 'bar', color: '#a9cdf5' },
        { key: 'intake.p', kind: 'bar', color: '#8fd3c7' },
        { key: 'intake.f', kind: 'bar', color: '#f6d488' },
        { key: 'target.c', kind: 'line', dashed: true, color: '#4b8fd0' },
        { key: 'target.p', kind: 'line', dashed: true, color: '#5da58f' },
        { key: 'target.f', kind: 'line', dashed: true, color: '#d9a83c' },
      ],
    },
    {
      id: 'c-weight', unit: 'kg', type: 'line',
      series: [
        { key: 'weight.kg', kind: 'line', color: '#60a5fa' },
        { key: 'weight.avg7', kind: 'line', color: '#b48ad6' },
      ],
    },
    {
      id: 'c-recovery', unit: 'bpm / ms', type: 'line',
      series: [
        { key: 'rhr', kind: 'line', color: '#f4a3a3' },
        { key: 'hrv', kind: 'line', color: '#b48ad6', axis: 'right' },
      ],
    },
    {
      id: 'c-training', unit: 'kcal / min', type: 'bar',
      series: [
        { key: 'workout.kcal', kind: 'bar', color: '#f6d488' },
        { key: 'workout.minutes', kind: 'line', color: '#e0b45c', axis: 'right' },
      ],
    },
  ];

  const state = { from: null, to: null, grain: 'day', custom: [], meta: null };
  let refreshGeneration = 0;
  let refreshAbort = null;
  let customGeneration = 0;
  let customAbort = null;
  let resizeFrame = null;

  function makeController() {
    return typeof AbortController === 'function' ? new AbortController() : null;
  }

  function isAbortError(err) {
    return Boolean(err && (err.name === 'AbortError' || err.code === 20));
  }

  function readUrl() {
    const p = new URLSearchParams(window.location.search);
    state.from = p.get('from');
    state.to = p.get('to');
    state.grain = p.get('grain') === 'week' ? 'week' : 'day';
    state.custom = (p.get('metric') || '').split(',').map((s) => s.trim()).filter(Boolean);
  }

  function writeUrl() {
    const p = new URLSearchParams();
    p.set('from', state.from);
    p.set('to', state.to);
    if (state.grain !== 'day') p.set('grain', state.grain);
    if (state.custom.length) p.set('metric', state.custom.join(','));
    window.history.replaceState({}, '', `${window.location.pathname}?${p.toString()}`);
  }

  function apiUrl(pathname, params) {
    const p = new URLSearchParams();
    for (const [k, v] of Object.entries(params || {})) {
      if (v !== null && v !== undefined) p.set(k, String(v));
    }
    const qs = p.toString();
    return qs ? `${pathname}?${qs}` : pathname;
  }

  async function json(url, signal) {
    const opts = { headers: { Accept: 'application/json' } };
    if (signal) opts.signal = signal;
    const res = await fetch(url, opts);
    const body = await res.json().catch(() => ({}));
    if (!res.ok || body.ok === false) throw new Error(body.error || `HTTP ${res.status}`);
    return body;
  }

  function fmt(v, digits) {
    if (v === null || v === undefined || !Number.isFinite(Number(v))) return '—';
    const n = Number(v);
    const d = digits === undefined ? (Math.abs(n) >= 100 ? 0 : 1) : digits;
    return n.toLocaleString(undefined, { minimumFractionDigits: d, maximumFractionDigits: d });
  }

  function setBanner(lines) {
    const el = $('banner');
    el.textContent = '';
    if (!lines.length) {
      el.hidden = true;
      return;
    }
    el.hidden = false;
    for (const l of lines) {
      const div = document.createElement('div');
      div.textContent = String(l);
      el.appendChild(div);
    }
  }

  /* ── summary strip ─────────────────────────────────────────────────── */
  function renderSummary(s) {
    const cells = [
      ['Days', `${s.days_complete} complete${s.days_provisional ? ` · ${s.days_provisional} provisional` : ''}`],
      ['Mean intake', `${fmt(s.mean_intake_kcal)} / ${fmt(s.mean_target_kcal)} kcal`],
      ['Mean out', `${fmt(s.mean_out_kcal)} kcal`],
      ['Mean deficit', `${fmt(s.mean_deficit_kcal)} kcal`],
      ['Protein', `${fmt(s.mean_protein_g)} / ${fmt(s.mean_protein_target_g)} g`],
      ['Floor hit', `${s.protein_floor_days} / ${s.days_complete} d`],
      ['Fat', `${fmt(s.mean_fat_g)} / ${fmt(s.mean_fat_ceiling_g)} g · over on ${s.fat_over_days} d`],
      ['Weight', `${fmt(s.mean_weight_kg)} kg${s.weight_first_kg && s.weight_last_kg && s.weight_first_kg !== s.weight_last_kg ? ` (${fmt(s.weight_last_kg - s.weight_first_kg, 1)} in range)` : ''}`],
      ['Sessions', `${s.sessions || 0} · ${fmt(s.total_workout_kcal, 0)} kcal · ${fmt(s.total_workout_minutes, 0)} min`],
      ['Sleep', `${fmt(s.mean_sleep_h, 1)} h`],
      ['RHR / HRV', `${fmt(s.mean_rhr, 0)} bpm / ${fmt(s.mean_hrv, 0)} ms`],
      ['Best deficit', s.best_deficit_day ? `${s.best_deficit_day.date} · ${fmt(s.best_deficit_day.deficit)}` : '—'],
    ];
    const container = $('summary');
    container.textContent = '';
    for (const [k, v] of cells) {
      const cell = document.createElement('div');
      cell.className = 'cell';
      const kSpan = document.createElement('span');
      kSpan.className = 'k';
      kSpan.textContent = k;
      const vSpan = document.createElement('span');
      vSpan.className = 'v';
      vSpan.textContent = v;
      cell.appendChild(kSpan);
      cell.appendChild(vSpan);
      container.appendChild(cell);
    }
  }

  /* ── charts ────────────────────────────────────────────────────────── */
  function extractSeriesFrame(points) {
    const arr = Array.isArray(points) ? points : [];
    return {
      labels: arr.map((p) => p.key),
      fromDates: arr.map((p) => p.from || p.key),
      toDates: arr.map((p) => p.to || p.key),
      provisional: arr.map((p) => Boolean(p.provisional)),
    };
  }

  function drawCanvasMessage(canvas, message) {
    const ctx = canvas.getContext('2d');
    if (!ctx) return;
    ctx.clearRect(0, 0, canvas.width, canvas.height);
    ctx.fillStyle = '#8b95a5';
    ctx.font = '12px JetBrains Mono, monospace';
    ctx.textAlign = 'center';
    ctx.fillText(String(message || ''), (canvas.clientWidth || canvas.width) / 2, (canvas.clientHeight || canvas.height) / 2);
  }

  async function renderPanel(def, generation = refreshGeneration, signal = null) {
    const canvas = $(def.id);
    if (!canvas) return;
    const keys = def.series.map((s) => s.key).concat((def.refs || []).map((r) => r.key));
    const url = apiUrl('/api/series', {
      metric: keys.join(','),
      from: state.from,
      to: state.to,
      grain: state.grain,
    });
    let data;
    try {
      data = await json(url, signal);
    } catch (err) {
      if (isAbortError(err) || generation !== refreshGeneration) return;
      canvas._chart = null;
      canvas._spec = null;
      drawCanvasMessage(canvas, `error: ${err.message || 'failed to load'}`);
      return;
    }
    if (generation !== refreshGeneration) return;

    const byKey = new Map((data.series || []).map((s) => [s.key, s]));
    const basePoints = (byKey.get(def.series[0].key) || { points: [] }).points;
    const { labels, fromDates, toDates, provisional } = extractSeriesFrame(basePoints);
    const series = def.series.map((s) => {
      const src = byKey.get(s.key);
      return {
        name: src ? src.label : s.key,
        unit: src ? src.unit : '',
        kind: s.kind,
        axis: s.axis,
        dashed: Boolean(s.dashed),
        color: s.color,
        values: src ? src.points.map((p) => p.value) : [],
      };
    });
    const thresholds = (def.refs || []).map((r) => {
      const src = byKey.get(r.key);
      const vals = src ? src.points.map((p) => p.value).filter((v) => Number.isFinite(v)) : [];
      return vals.length ? { value: vals.reduce((a, b) => a + b, 0) / vals.length, label: r.label, color: r.color } : null;
    }).filter(Boolean);
    const unitEl = document.getElementById(def.id.replace('c-', 'u-'));
    if (unitEl) unitEl.textContent = def.unit;

    const card = canvas.closest('.card');
    if (card) {
      let legend = card.querySelector('.legend');
      if (!legend) {
        legend = document.createElement('div');
        legend.className = 'legend';
        card.insertBefore(legend, canvas);
      }
      legend.textContent = '';
      for (const s of series.filter((item) => item.values.some((v) => v !== null))) {
        const span = document.createElement('span');
        span.className = 'lg';
        const icon = document.createElement('i');
        icon.className = `${s.kind === 'line' ? 'ln' : 'br'}${s.dashed ? ' dash' : ''}`;
        if (s.color) icon.style.setProperty('--c', s.color);
        span.appendChild(icon);
        span.appendChild(document.createTextNode(String(s.name)));
        legend.appendChild(span);
      }
    }
    Charts.render(canvas, { type: def.type, labels, fromDates, toDates, series, thresholds, provisional });
  }

  function drawEmptyCustomPrompt(canvas) {
    canvas._chart = null;
    canvas._spec = null;
    const ctx = canvas.getContext('2d');
    ctx.clearRect(0, 0, canvas.width, canvas.height);
    ctx.fillStyle = Charts.PASTEL.dim;
    ctx.font = '13px Inter, system-ui, sans-serif';
    ctx.textAlign = 'center';
    ctx.fillText('pick one or more metrics below', (canvas.clientWidth || 600) / 2, 60);
  }

  async function renderCustom(parentSignal = null) {
    const canvas = $('c-custom');
    if (!canvas) return;
    if (customAbort) customAbort.abort();
    customGeneration += 1;
    const myGen = customGeneration;

    if (!state.custom.length) {
      drawEmptyCustomPrompt(canvas);
      return;
    }

    customAbort = makeController();
    const signal = parentSignal || (customAbort ? customAbort.signal : null);
    const url = apiUrl('/api/series', {
      metric: state.custom.join(','),
      from: state.from,
      to: state.to,
      grain: state.grain,
    });
    try {
      const data = await json(url, signal);
      if (myGen !== customGeneration) return;
      const firstSeries = data.series && data.series[0] ? data.series[0].points : [];
      const { labels, fromDates, toDates, provisional } = extractSeriesFrame(firstSeries);
      const colors = ['#60a5fa', '#8fd3c7', '#f6d488', '#b48ad6', '#f4a3a3', '#7fc4a8', '#c7b9f5'];
      const units = [...new Set((data.series || []).map((s) => s.unit))];
      const series = (data.series || []).map((s, i) => ({
        name: s.label,
        unit: s.unit,
        kind: i === 0 || s.agg === 'sum' ? 'bar' : 'line',
        axis: units[0] === s.unit ? 'left' : 'right',
        color: colors[i % colors.length],
        values: s.points.map((p) => p.value),
      }));
      Charts.render(canvas, { type: 'bar', labels, fromDates, toDates, series, provisional });
    } catch (err) {
      if (isAbortError(err) || myGen !== customGeneration) return;
      canvas._chart = null;
      canvas._spec = null;
      drawCanvasMessage(canvas, `error: ${err.message || 'failed to load'}`);
    }
  }

  function renderPicker() {
    const el = $('metric-picker');
    const groups = new Map();
    for (const m of state.meta.metrics) {
      if (!groups.has(m.group)) groups.set(m.group, []);
      groups.get(m.group).push(m);
    }
    el.textContent = '';
    for (const [g, items] of groups.entries()) {
      const groupDiv = document.createElement('div');
      groupDiv.className = 'pick-group';
      const head = document.createElement('span');
      head.className = 'pick-head';
      head.textContent = String(g);
      groupDiv.appendChild(head);
      for (const m of items) {
        const label = document.createElement('label');
        label.className = 'pick';
        const box = document.createElement('input');
        box.type = 'checkbox';
        box.value = String(m.key);
        box.checked = state.custom.includes(m.key);
        box.addEventListener('change', () => {
          state.custom = [...el.querySelectorAll('input:checked')].map((b) => b.value);
          writeUrl();
          renderCustom();
        });
        const span = document.createElement('span');
        span.appendChild(document.createTextNode(`${m.label} `));
        const em = document.createElement('em');
        em.textContent = String(m.unit);
        span.appendChild(em);
        label.appendChild(box);
        label.appendChild(span);
        groupDiv.appendChild(label);
      }
      el.appendChild(groupDiv);
    }
  }

  function redrawAllLocal() {
    for (const def of PANELS) {
      const canvas = $(def.id);
      if (canvas && Charts.redraw) Charts.redraw(canvas);
    }
    const customCanvas = $('c-custom');
    if (customCanvas) {
      if (state.custom.length && Charts.redraw) Charts.redraw(customCanvas);
      else if (!state.custom.length) drawEmptyCustomPrompt(customCanvas);
    }
  }

  async function refresh({ refetchMeta = false } = {}) {
    if (refreshAbort) refreshAbort.abort();
    refreshGeneration += 1;
    const generation = refreshGeneration;
    refreshAbort = makeController();
    const signal = refreshAbort ? refreshAbort.signal : null;

    const status = $('status');
    status.textContent = 'loading…';
    const t0 = performance.now();
    try {
      let metaLoaded = false;
      if (refetchMeta || !state.meta) {
        const fetchedMeta = await json('/api/meta', signal);
        if (generation !== refreshGeneration) return;
        state.meta = fetchedMeta;
        metaLoaded = true;
      }
      if (!state.from || !state.to) {
        const cov = state.meta.coverage.food;
        state.to = state.meta.today;
        state.from = cov && cov.first
          ? (cov.first > addDays(state.to, -29) ? cov.first : addDays(state.to, -29))
          : addDays(state.to, -29);
        writeUrl();
      }
      $('from').value = state.from;
      $('to').value = state.to;
      $('grain').value = state.grain;
      $('tz-label').textContent = `${state.meta.timezone} · UTC${state.meta.offset_hours >= 0 ? '+' : ''}${state.meta.offset_hours}`;

      const [summary] = await Promise.all([
        json(apiUrl('/api/summary', { from: state.from, to: state.to }), signal),
        ...PANELS.map((def) => renderPanel(def, generation, signal)),
        renderCustom(signal),
      ]);
      if (generation !== refreshGeneration) return;

      renderSummary(summary);
      if (metaLoaded) renderPicker();

      const banners = [];
      const q = state.meta.quality;
      if (q.lag_warning) {
        banners.push(`⚠️ Watch sync is ${Math.round(q.lag_minutes / 60 * 10) / 10} h behind (last sample ${q.last_energy_sample_at || '—'}). Today is provisional.`);
      }
      if (summary.days_provisional) {
        banners.push(`Shaded day(s) are provisional — excluded from every average above.`);
      }
      const cov = state.meta.coverage.food;
      if (cov && cov.first && state.from < cov.first) {
        banners.push(`Food data starts ${cov.first} (energy goes back to ${state.meta.coverage.energy.first}); days before that have energy but no intake.`);
      }
      setBanner(banners);

      status.textContent = `range ${state.from} → ${state.to} · grain ${state.grain} · ${Math.round(performance.now() - t0)} ms`;
    } catch (err) {
      if (isAbortError(err) || generation !== refreshGeneration) return;
      setBanner([`⚠️ ${err.message}`]);
      status.textContent = `error: ${err.message}`;
    }
  }

  function addDays(iso, n) {
    const d = new Date(`${iso}T00:00:00Z`);
    d.setUTCDate(d.getUTCDate() + n);
    return d.toISOString().slice(0, 10);
  }

  function wire() {
    document.querySelectorAll('.preset').forEach((btn) => {
      btn.addEventListener('click', () => {
        const days = Number(btn.dataset.days);
        const anchorTo = state.meta ? state.meta.today : state.to;
        if (!anchorTo) return;
        state.to = anchorTo;
        state.from = addDays(state.to, -(days - 1));
        writeUrl();
        refresh();
      });
    });
    $('apply').addEventListener('click', () => {
      const f = $('from').value;
      const t = $('to').value;
      if (f) state.from = f;
      if (t) state.to = t;
      state.grain = $('grain').value;
      writeUrl();
      refresh();
    });
    ['from', 'to'].forEach((id) => $(id).addEventListener('change', () => $('apply').click()));
    $('grain').addEventListener('change', () => $('apply').click());
    document.addEventListener('chart-zoom', (ev) => {
      state.from = ev.detail.from;
      state.to = ev.detail.to;
      writeUrl();
      refresh();
    });
    window.addEventListener('resize', () => {
      if (typeof requestAnimationFrame === 'function') {
        if (resizeFrame !== null) return;
        resizeFrame = requestAnimationFrame(() => {
          resizeFrame = null;
          redrawAllLocal();
        });
      } else {
        redrawAllLocal();
      }
    });
    if (window.matchMedia) {
      const darkMedia = window.matchMedia('(prefers-color-scheme: dark)');
      if (darkMedia && typeof darkMedia.addEventListener === 'function') {
        darkMedia.addEventListener('change', redrawAllLocal);
      }
    }
    document.querySelectorAll('canvas').forEach(Charts.attach);
  }

  readUrl();
  wire();
  refresh({ refetchMeta: true });
})();
