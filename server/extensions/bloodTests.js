'use strict';
const crypto = require('crypto');
const {
    httpError,
    withTransaction,
    tableExists,
    tableColumns,
    isIsoDate,
    numOrNull,
    round,
} = require('./dbHelpers');
const { ensureArtifactTable } = require('./artifacts');

const LOWER_IS_BETTER_CODES = new Set([
    'apob', 'ldl', 'ldl_c', 'hs_crp', 'tg', 'triglycerides', 'hba1c',
    'fasting_insulin', 'remnant_cholesterol', 'total_cholesterol_hdl_ratio',
    'triglycerides_hdl_ratio', 'lp_a', 'homocysteine', 'non_hdl',
]);
const HIGHER_IS_BETTER_CODES = new Set(['hdl', 'egfr', 'vo2_max']);
const DEFAULT_PINNED_CODES = ['apob', 'hba1c', 'hs_crp', 'ldl', 'hdl', 'tg', 'ferritin', 'vitamin_d'];

function inferDirectionality(code, explicit) {
    if (explicit && ['lower_better', 'higher_better', 'mid_band', 'informational'].includes(explicit)) {
        return explicit;
    }
    if (LOWER_IS_BETTER_CODES.has(code)) return 'lower_better';
    if (HIGHER_IS_BETTER_CODES.has(code)) return 'higher_better';
    return 'mid_band';
}

function parseQualifiedValue(raw) {
    if (typeof raw === 'number' && Number.isFinite(raw)) {
        return { value: raw, qualifier: '=', rawText: String(raw) };
    }
    if (typeof raw !== 'string') return null;
    const trimmed = raw.trim();
    const m = trimmed.match(/^(<=|>=|<|>|=)?\s*(-?\d+(?:\.\d+)?)$/);
    if (!m) return null;
    return {
        value: Number(m[2]),
        qualifier: m[1] || '=',
        rawText: trimmed,
    };
}

function computeBand({ value, qualifier, directionality, labRefLow, labRefHigh, optLow, optHigh }) {
    if (value === null || !Number.isFinite(value)) return 'in_range';
    if (qualifier === '<' || qualifier === '<=') {
        if (directionality === 'lower_better') return 'censored';
    }
    if (directionality === 'lower_better') {
        if (optHigh !== null && value <= optHigh) return 'optimal';
        if (labRefHigh !== null && value > labRefHigh) return 'out_of_range';
        if (optHigh !== null && labRefHigh !== null && value > optHigh && value <= labRefHigh) return 'in_range';
        return 'in_range';
    }
    if (directionality === 'higher_better') {
        if (optLow !== null && value >= optLow) return 'optimal';
        if (labRefLow !== null && value < labRefLow) return 'out_of_range';
        return 'in_range';
    }
    if (directionality === 'mid_band') {
        if (optLow !== null && optHigh !== null && value >= optLow && value <= optHigh) return 'optimal';
        if ((labRefLow !== null && value < labRefLow) || (labRefHigh !== null && value > labRefHigh)) return 'out_of_range';
        return 'in_range';
    }
    return 'in_range';
}

function createBloodTestsExtension({ db, mode, artifactsDir }) {
    async function init() {
        if (mode !== 'readwrite') return;
        await ensureArtifactTable(db);
        const hasV2 = await tableExists(db, 'lab_panels');
        const hasV1 = await tableExists(db, 'panels');
        if (!hasV2 && !hasV1) {
            await db.exec(`
                CREATE TABLE IF NOT EXISTS lab_panels (
                    id TEXT PRIMARY KEY,
                    panel_date TEXT NOT NULL,
                    draw_time TEXT,
                    fasting_hours REAL,
                    source TEXT NOT NULL,
                    external_report_id TEXT DEFAULT '',
                    panel_status TEXT NOT NULL DEFAULT 'complete'
                        CHECK (panel_status IN ('complete','partial','stub')),
                    notes TEXT,
                    artifact_sha256 TEXT,
                    created_at TEXT DEFAULT CURRENT_TIMESTAMP,
                    updated_at TEXT DEFAULT CURRENT_TIMESTAMP,
                    deleted_at TEXT,
                    UNIQUE(panel_date, source, external_report_id)
                );
                CREATE TABLE IF NOT EXISTS biomarkers (
                    code TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    category TEXT NOT NULL DEFAULT 'general',
                    canonical_unit TEXT,
                    directionality TEXT NOT NULL DEFAULT 'mid_band'
                        CHECK (directionality IN ('lower_better','higher_better','mid_band','informational')),
                    optimal_low REAL,
                    optimal_high REAL,
                    optimal_source TEXT
                );
                CREATE TABLE IF NOT EXISTS lab_results (
                    id TEXT PRIMARY KEY,
                    panel_id TEXT NOT NULL REFERENCES lab_panels(id) ON DELETE CASCADE,
                    biomarker_code TEXT NOT NULL REFERENCES biomarkers(code),
                    value REAL NOT NULL,
                    qualifier TEXT NOT NULL DEFAULT '=' CHECK (qualifier IN ('=','<','<=','>','>=')),
                    raw_value_text TEXT,
                    raw_unit TEXT,
                    unit_verified INTEGER NOT NULL DEFAULT 1,
                    lab_ref_low REAL,
                    lab_ref_high REAL,
                    assay_method TEXT,
                    raw_status TEXT,
                    computed_band TEXT NOT NULL DEFAULT 'in_range'
                        CHECK (computed_band IN ('optimal','in_range','borderline','out_of_range','censored')),
                    updated_at TEXT DEFAULT CURRENT_TIMESTAMP,
                    UNIQUE(panel_id, biomarker_code)
                );
                CREATE INDEX IF NOT EXISTS idx_lab_results_panel ON lab_results(panel_id);
                CREATE INDEX IF NOT EXISTS idx_lab_results_code ON lab_results(biomarker_code);
            `);
        }
    }

    async function detectFlavor() {
        if (await tableExists(db, 'lab_panels') && await tableExists(db, 'lab_results')) return 'v2';
        if (await tableExists(db, 'panels') && await tableExists(db, 'results')) return 'v1';
        return 'none';
    }

    async function loadJoinedResults() {
        const flavor = await detectFlavor();
        if (flavor === 'none') return { panels: [], markers: [], results: [] };

        if (flavor === 'v2') {
            const panels = await db.all(
                `SELECT * FROM lab_panels WHERE deleted_at IS NULL AND source != 'DXA_FitPal' ORDER BY panel_date DESC`,
            );
            const markers = await db.all(`SELECT * FROM biomarkers ORDER BY code ASC`);
            const results = await db.all(
                `SELECT r.*, p.panel_date, p.source AS panel_source, p.draw_time, p.fasting_hours,
                        b.name AS biomarker_name, b.category, b.canonical_unit, b.directionality,
                        b.optimal_low, b.optimal_high, b.optimal_source
                   FROM lab_results r
                   JOIN lab_panels p ON p.id = r.panel_id
                   JOIN biomarkers b ON b.code = r.biomarker_code
                  WHERE p.deleted_at IS NULL AND p.source != 'DXA_FitPal'
                  ORDER BY p.panel_date DESC, b.code ASC`,
            );
            return {
                panels,
                markers: markers.map((m) => ({
                    code: m.code,
                    name: m.name,
                    category: m.category || 'general',
                    unit: m.canonical_unit || m.unit || null,
                    directionality: inferDirectionality(m.code, m.directionality),
                    optimal_low: numOrNull(m.optimal_low),
                    optimal_high: numOrNull(m.optimal_high),
                    optimal_source: m.optimal_source || null,
                })),
                results: results.map((r) => ({
                    id: r.id,
                    panel_id: r.panel_id,
                    panel_date: r.panel_date,
                    source: r.panel_source,
                    code: r.biomarker_code,
                    name: r.biomarker_name,
                    category: r.category || 'general',
                    unit: r.canonical_unit || r.raw_unit || null,
                    value: numOrNull(r.value),
                    qualifier: r.qualifier || '=',
                    raw_value_text: r.raw_value_text || (r.qualifier && r.qualifier !== '=' ? `${r.qualifier}${r.value}` : String(r.value)),
                    unit_verified: Number(r.unit_verified ?? 1) === 1,
                    lab_ref_low: numOrNull(r.lab_ref_low),
                    lab_ref_high: numOrNull(r.lab_ref_high),
                    optimal_low: numOrNull(r.optimal_low),
                    optimal_high: numOrNull(r.optimal_high),
                    directionality: inferDirectionality(r.biomarker_code, r.directionality),
                    raw_status: r.raw_status || null,
                    computed_band: r.computed_band || computeBand({
                        value: numOrNull(r.value),
                        qualifier: r.qualifier || '=',
                        directionality: inferDirectionality(r.biomarker_code, r.directionality),
                        labRefLow: numOrNull(r.lab_ref_low),
                        labRefHigh: numOrNull(r.lab_ref_high),
                        optLow: numOrNull(r.optimal_low),
                        optHigh: numOrNull(r.optimal_high),
                    }),
                })),
            };
        }

        // v1 compatibility mode (tom_health.db panels/biomarkers/results)
        const panels = await db.all(
            `SELECT p.*, COUNT(r.id) AS result_count
               FROM panels p
               LEFT JOIN results r ON r.panel_id = p.id
              WHERE COALESCE(p.source, '') != 'DXA_FitPal'
              GROUP BY p.id
              ORDER BY p.panel_date DESC`,
        );
        const markers = await db.all(`SELECT * FROM biomarkers ORDER BY code ASC`);
        const results = await db.all(
            `SELECT r.id, r.panel_id, r.value, r.status AS raw_status,
                    p.panel_date, p.source AS panel_source,
                    b.code, b.name, b.unit, b.ref_low, b.ref_high, b.category, b.optimal_low, b.optimal_high
               FROM results r
               JOIN panels p ON p.id = r.panel_id
               JOIN biomarkers b ON b.id = r.biomarker_id
              WHERE COALESCE(p.source, '') != 'DXA_FitPal'
              ORDER BY p.panel_date DESC, b.code ASC`,
        );

        return {
            panels: panels.map((p) => ({
                id: String(p.id),
                panel_date: p.panel_date,
                source: p.source || 'Unknown',
                panel_status: Number(p.result_count) > 0 ? 'complete' : 'stub',
                notes: p.notes || null,
                result_count: Number(p.result_count) || 0,
            })),
            markers: markers.map((m) => ({
                code: m.code,
                name: m.name,
                category: m.category || 'general',
                unit: m.unit || null,
                directionality: inferDirectionality(m.code, null),
                optimal_low: numOrNull(m.optimal_low),
                optimal_high: numOrNull(m.optimal_high),
                optimal_source: null,
            })),
            results: results.map((r) => {
                const dir = inferDirectionality(r.code, null);
                const val = numOrNull(r.value);
                const isHsCrpCensored = r.code === 'hs_crp' && val === 0.5;
                const qualifier = isHsCrpCensored ? '<' : '=';
                return {
                    id: String(r.id),
                    panel_id: String(r.panel_id),
                    panel_date: r.panel_date,
                    source: r.panel_source || 'Unknown',
                    code: r.code,
                    name: r.name,
                    category: r.category || 'general',
                    unit: r.unit || null,
                    value: val,
                    qualifier,
                    raw_value_text: isHsCrpCensored ? '<0.5' : String(val),
                    unit_verified: true,
                    lab_ref_low: numOrNull(r.ref_low),
                    lab_ref_high: numOrNull(r.ref_high),
                    optimal_low: numOrNull(r.optimal_low),
                    optimal_high: numOrNull(r.optimal_high),
                    directionality: dir,
                    raw_status: r.raw_status || null,
                    computed_band: computeBand({
                        value: val,
                        qualifier,
                        directionality: dir,
                        labRefLow: numOrNull(r.ref_low),
                        labRefHigh: numOrNull(r.ref_high),
                        optLow: numOrNull(r.optimal_low),
                        optHigh: numOrNull(r.optimal_high),
                    }),
                };
            }),
        };
    }

    return {
        id: 'blood-tests',
        schemaVersion: '1.0.0',
        displayName: 'Blood Biomarkers',
        mode,
        artifactsDir,
        capabilities: ['read', ...(mode === 'readwrite' ? ['write', 'artifacts'] : []), 'pinned_markers', 'timeseries'],
        uiCards: [
            {
                card_id: 'blood-tests.biomarker_tracker',
                title: 'Biomarker Tracker',
                subtitle: 'Pinned blood markers, optimal ranges & draw trends',
                renderer: 'native',
                configurable: true,
            },
        ],
        init,

        async getCoverage() {
            const { panels, markers, results } = await loadJoinedResults();
            const nonEmptyPanels = panels.filter((p) => p.panel_status !== 'stub');
            if (!results.length) {
                return { first_date: null, last_date: null, record_count: 0, panel_count: 0, marker_count: markers.length };
            }
            const dates = results.map((r) => r.panel_date).sort();
            return {
                first_date: dates[0],
                last_date: dates[dates.length - 1],
                record_count: results.length,
                panel_count: nonEmptyPanels.length,
                marker_count: markers.length,
                last_updated_at: dates[dates.length - 1],
            };
        },

        getSchema() {
            return {
                extension_id: 'blood-tests',
                schema_version: '1.0.0',
                directionality_enum: ['lower_better', 'higher_better', 'mid_band', 'informational'],
                qualifier_enum: ['=', '<', '<=', '>', '>='],
                computed_band_enum: ['optimal', 'in_range', 'borderline', 'out_of_range', 'censored'],
                entities: {
                    panels: {
                        type: 'object',
                        required: ['panel_date', 'source', 'results'],
                        properties: {
                            panel_date: { type: 'string', format: 'date' },
                            draw_time: { type: 'string' },
                            fasting_hours: { type: 'number' },
                            source: { type: 'string' },
                            external_report_id: { type: 'string' },
                            panel_status: { type: 'string', enum: ['complete', 'partial', 'stub'] },
                            results: {
                                type: 'array',
                                items: {
                                    type: 'object',
                                    required: ['biomarker_code', 'value'],
                                    properties: {
                                        biomarker_code: { type: 'string' },
                                        value: { type: ['number', 'string'] },
                                        raw_unit: { type: 'string' },
                                        unit_verified: { type: 'boolean' },
                                        lab_ref_low: { type: 'number' },
                                        lab_ref_high: { type: 'number' },
                                        raw_status: { type: 'string' },
                                    },
                                },
                            },
                        },
                    },
                },
            };
        },

        async getSummary(query = {}) {
            const { panels, markers, results } = await loadJoinedResults();
            const requestedCodes = typeof query.codes === 'string' && query.codes.trim()
                ? query.codes.split(',').map((c) => c.trim().toLowerCase()).filter(Boolean)
                : null;

            const byCode = new Map();
            for (const r of results) {
                if (!byCode.has(r.code)) byCode.set(r.code, []);
                byCode.get(r.code).push(r);
            }

            const availableCodes = Array.from(byCode.keys());
            const selectedCodes = requestedCodes
                ? requestedCodes.filter((c) => byCode.has(c))
                : DEFAULT_PINNED_CODES.filter((c) => byCode.has(c));
            const finalCodes = selectedCodes.length ? selectedCodes : availableCodes.slice(0, 8);

            const tracked = finalCodes.map((code) => {
                const series = byCode.get(code) || [];
                const latest = series[0];
                const prior = series.length >= 2 ? series[1] : null;
                const delta = (latest && prior && latest.value !== null && prior.value !== null && latest.qualifier === '=' && prior.qualifier === '=')
                    ? round(latest.value - prior.value, 2)
                    : null;
                return {
                    code: latest.code,
                    name: latest.name,
                    category: latest.category,
                    unit: latest.unit,
                    directionality: latest.directionality,
                    latest_value: latest.value,
                    qualifier: latest.qualifier,
                    display_value: latest.raw_value_text,
                    panel_date: latest.panel_date,
                    source: latest.source,
                    unit_verified: latest.unit_verified,
                    lab_ref_low: latest.lab_ref_low,
                    lab_ref_high: latest.lab_ref_high,
                    optimal_low: latest.optimal_low,
                    optimal_high: latest.optimal_high,
                    computed_band: latest.computed_band,
                    raw_status: latest.raw_status,
                    delta_vs_prior: delta,
                    prior_panel_date: prior ? prior.panel_date : null,
                    history: series.slice(0, 12).reverse().map((pt) => ({
                        panel_date: pt.panel_date,
                        value: pt.value,
                        qualifier: pt.qualifier,
                        source: pt.source,
                        computed_band: pt.computed_band,
                    })),
                };
            });

            const nonStubPanels = panels.filter((p) => p.panel_status !== 'stub');
            const flaggedLatest = [];
            for (const [, series] of byCode) {
                if (series[0].computed_band === 'out_of_range') {
                    flaggedLatest.push({
                        code: series[0].code,
                        name: series[0].name,
                        display_value: series[0].raw_value_text,
                        unit: series[0].unit,
                        panel_date: series[0].panel_date,
                        source: series[0].source,
                    });
                }
            }

            return {
                extension_id: 'blood-tests',
                panel_count: nonStubPanels.length,
                marker_count: availableCodes.length,
                result_count: results.length,
                latest_panel_date: nonStubPanels.length ? nonStubPanels[0].panel_date : null,
                tracked_markers: tracked,
                flagged_latest: flaggedLatest,
                available_markers: availableCodes.map((code) => {
                    const first = byCode.get(code)[0];
                    return {
                        code,
                        name: first.name,
                        category: first.category,
                        unit: first.unit,
                        latest_date: first.panel_date,
                    };
                }).sort((a, b) => a.name.localeCompare(b.name)),
            };
        },

        async getRecords(query = {}) {
            const { panels, markers, results } = await loadJoinedResults();
            const entity = query.entity || 'results';
            if (entity === 'panels') {
                return { extension_id: 'blood-tests', entity: 'panels', count: panels.length, records: panels };
            }
            if (entity === 'biomarkers') {
                return { extension_id: 'blood-tests', entity: 'biomarkers', count: markers.length, records: markers };
            }
            let filtered = results;
            if (isIsoDate(query.from)) filtered = filtered.filter((r) => r.panel_date >= query.from);
            if (isIsoDate(query.to)) filtered = filtered.filter((r) => r.panel_date <= query.to);
            if (typeof query.codes === 'string' && query.codes.trim()) {
                const set = new Set(query.codes.split(',').map((c) => c.trim().toLowerCase()));
                filtered = filtered.filter((r) => set.has(r.code));
            }
            if (typeof query.source === 'string' && query.source.trim()) {
                filtered = filtered.filter((r) => r.source.toLowerCase() === query.source.trim().toLowerCase());
            }
            return { extension_id: 'blood-tests', entity: 'results', count: filtered.length, records: filtered };
        },

        async ingestRecord(body, { dryRun = false } = {}) {
            if (mode !== 'readwrite') {
                const err = new Error('Extension is configured as read-only');
                err.statusCode = 403;
                throw err;
            }
            await init();

            // Support registering biomarker catalog definitions directly
            if (body && body.entity === 'biomarkers' && Array.isArray(body.biomarkers)) {
                for (const b of body.biomarkers) {
                    if (!b || typeof b !== 'object' || !b.code || !b.name) {
                        throw httpError(400, 'Biomarker definition requires code and name');
                    }
                }
                if (dryRun) return { dry_run: true, count: body.biomarkers.length };
                const cols = await tableColumns(db, 'biomarkers');
                await withTransaction(db, async () => {
                    for (const b of body.biomarkers) {
                        const dir = inferDirectionality(b.code, b.directionality);
                        if (cols.has('canonical_unit')) {
                            await db.run(
                                `INSERT INTO biomarkers (code, name, category, canonical_unit, directionality, optimal_low, optimal_high, optimal_source)
                                 VALUES (?,?,?,?,?,?,?,?)
                                 ON CONFLICT(code) DO UPDATE SET
                                    name=excluded.name, category=excluded.category, canonical_unit=excluded.canonical_unit,
                                    directionality=excluded.directionality, optimal_low=excluded.optimal_low,
                                    optimal_high=excluded.optimal_high, optimal_source=excluded.optimal_source`,
                                [b.code, b.name, b.category || 'general', b.canonical_unit || b.unit || null, dir, numOrNull(b.optimal_low), numOrNull(b.optimal_high), b.optimal_source || null],
                            );
                        } else {
                            await db.run(
                                `INSERT INTO biomarkers (code, name, unit, ref_low, ref_high, category, optimal_low, optimal_high)
                                 VALUES (?,?,?,?,?,?,?,?)
                                 ON CONFLICT(code) DO UPDATE SET
                                    name=excluded.name, unit=excluded.unit, category=excluded.category,
                                    optimal_low=excluded.optimal_low, optimal_high=excluded.optimal_high`,
                                [b.code, b.name, b.canonical_unit || b.unit || null, numOrNull(b.ref_low), numOrNull(b.ref_high), b.category || 'general', numOrNull(b.optimal_low), numOrNull(b.optimal_high)],
                            );
                        }
                    }
                });
                return { status: 'upserted', entity: 'biomarkers', count: body.biomarkers.length };
            }

            if (!body || !isIsoDate(body.panel_date) || !body.source) {
                const err = new Error('Panel ingest requires panel_date (YYYY-MM-DD) and source');
                err.statusCode = 400;
                throw err;
            }
            const items = Array.isArray(body.results) ? body.results : [];
            const knownRows = await db.all(`SELECT * FROM biomarkers`);
            const knownByCode = new Map(knownRows.map((m) => [m.code, m]));

            const unknownCodes = [];
            const parsedItems = [];
            for (const item of items) {
                if (!item || typeof item !== 'object') {
                    throw httpError(400, 'Each result entry must be a JSON object');
                }
                const code = typeof item.biomarker_code === 'string' ? item.biomarker_code.trim() : '';
                if (!knownByCode.has(code)) {
                    unknownCodes.push(code || '<empty>');
                    continue;
                }
                const parsed = parseQualifiedValue(item.value);
                if (!parsed) {
                    const err = new Error(`Unparseable value for ${code}: ${item.value}`);
                    err.statusCode = 400;
                    throw err;
                }
                const meta = knownByCode.get(code);
                const dir = inferDirectionality(code, meta.directionality);
                const labRefLow = numOrNull(item.lab_ref_low ?? meta.ref_low);
                const labRefHigh = numOrNull(item.lab_ref_high ?? meta.ref_high);
                const band = computeBand({
                    value: parsed.value,
                    qualifier: parsed.qualifier,
                    directionality: dir,
                    labRefLow,
                    labRefHigh,
                    optLow: numOrNull(meta.optimal_low),
                    optHigh: numOrNull(meta.optimal_high),
                });
                parsedItems.push({
                    code,
                    meta,
                    value: parsed.value,
                    qualifier: parsed.qualifier,
                    raw_value_text: parsed.rawText,
                    raw_unit: item.raw_unit || meta.canonical_unit || meta.unit || null,
                    unit_verified: item.unit_verified === false ? 0 : 1,
                    lab_ref_low: labRefLow,
                    lab_ref_high: labRefHigh,
                    assay_method: item.assay_method || null,
                    raw_status: item.raw_status || null,
                    computed_band: band,
                });
            }

            if (unknownCodes.length) {
                const err = new Error(`Unknown biomarker_code(s) (register in biomarkers first): ${unknownCodes.join(', ')}`);
                err.statusCode = 422;
                throw err;
            }

            if (dryRun) {
                return { dry_run: true, valid: true, result_count: parsedItems.length, results: parsedItems.map((p) => ({ code: p.code, value: p.value, qualifier: p.qualifier, computed_band: p.computed_band })) };
            }

            const flavor = await detectFlavor();
            const panelId = body.id || crypto.randomUUID();
            const VALID_PANEL_STATUS = new Set(['complete', 'partial', 'stub']);
            const panelStatus = parsedItems.length === 0 ? 'stub' : (body.panel_status || 'complete');
            if (!VALID_PANEL_STATUS.has(panelStatus)) {
                throw httpError(422, `Invalid panel_status: ${panelStatus}. Allowed: complete, partial, stub`);
            }

            return await withTransaction(db, async () => {
                if (flavor === 'v2') {
                    const extReportId = body.external_report_id || '';
                    const existing = await db.get(
                        `SELECT id FROM lab_panels WHERE panel_date = ? AND source = ? AND external_report_id = ?`,
                        [body.panel_date, body.source, extReportId],
                    );
                    const effectivePanelId = existing ? existing.id : panelId;
                    await db.run(
                        `INSERT INTO lab_panels
                            (id, panel_date, draw_time, fasting_hours, source, external_report_id, panel_status, notes, artifact_sha256, updated_at, deleted_at)
                         VALUES (?,?,?,?,?,?,?,?,?,CURRENT_TIMESTAMP,NULL)
                         ON CONFLICT(panel_date, source, external_report_id) DO UPDATE SET
                            draw_time=excluded.draw_time, fasting_hours=excluded.fasting_hours,
                            panel_status=excluded.panel_status, notes=excluded.notes,
                            artifact_sha256=COALESCE(excluded.artifact_sha256, lab_panels.artifact_sha256),
                            updated_at=CURRENT_TIMESTAMP, deleted_at=NULL`,
                        [effectivePanelId, body.panel_date, body.draw_time || null, numOrNull(body.fasting_hours), body.source, extReportId, panelStatus, body.notes || null, body.artifact_sha256 || null],
                    );
                    for (const p of parsedItems) {
                        await db.run(
                            `INSERT INTO lab_results
                                (id, panel_id, biomarker_code, value, qualifier, raw_value_text, raw_unit,
                                 unit_verified, lab_ref_low, lab_ref_high, assay_method, raw_status, computed_band, updated_at)
                             VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,CURRENT_TIMESTAMP)
                             ON CONFLICT(panel_id, biomarker_code) DO UPDATE SET
                                value=excluded.value, qualifier=excluded.qualifier, raw_value_text=excluded.raw_value_text,
                                raw_unit=excluded.raw_unit, unit_verified=excluded.unit_verified,
                                lab_ref_low=excluded.lab_ref_low, lab_ref_high=excluded.lab_ref_high,
                                assay_method=excluded.assay_method, raw_status=excluded.raw_status,
                                computed_band=excluded.computed_band, updated_at=CURRENT_TIMESTAMP`,
                            [crypto.randomUUID(), effectivePanelId, p.code, p.value, p.qualifier, p.raw_value_text, p.raw_unit, p.unit_verified, p.lab_ref_low, p.lab_ref_high, p.assay_method, p.raw_status, p.computed_band],
                        );
                    }
                    return { status: 'upserted', panel_id: effectivePanelId, result_count: parsedItems.length };
                }

                // v1 fallback
                await db.run(
                    `INSERT INTO panels (panel_date, source, notes) VALUES (?,?,?)
                     ON CONFLICT(panel_date) DO UPDATE SET source=excluded.source, notes=excluded.notes`,
                    [body.panel_date, body.source, body.notes || null],
                );
                const pRow = await db.get(`SELECT id FROM panels WHERE panel_date = ?`, [body.panel_date]);
                for (const p of parsedItems) {
                    await db.run(
                        `INSERT INTO results (panel_id, biomarker_id, value, status)
                         VALUES (?,?,?,?)
                         ON CONFLICT(panel_id, biomarker_id) DO UPDATE SET value=excluded.value, status=excluded.status`,
                        [pRow.id, p.meta.id, p.value, p.raw_status],
                    );
                }
                return { status: 'upserted', panel_id: String(pRow.id), result_count: parsedItems.length };
            });
        },

        async patchRecord(id, body) {
            if (mode !== 'readwrite') {
                const err = new Error('Extension is configured as read-only');
                err.statusCode = 403;
                throw err;
            }
            const flavor = await detectFlavor();
            if (flavor !== 'v2') {
                const err = new Error('PATCH requires standardized v2 blood-tests schema');
                err.statusCode = 400;
                throw err;
            }
            const updates = [];
            const params = [];
            if (Object.hasOwn(body, 'unit_verified')) {
                updates.push('unit_verified = ?');
                params.push(body.unit_verified ? 1 : 0);
            }
            if (Object.hasOwn(body, 'raw_unit')) {
                updates.push('raw_unit = ?');
                params.push(body.raw_unit);
            }
            let parsedValue = null;
            if (Object.hasOwn(body, 'value')) {
                parsedValue = parseQualifiedValue(body.value);
                if (!parsedValue) {
                    throw httpError(400, 'Invalid value');
                }
            }
            if (!updates.length && !parsedValue) {
                throw httpError(400, 'No patchable fields provided');
            }
            return await withTransaction(db, async () => {
                if (parsedValue) {
                    const existing = await db.get(
                        `SELECT r.biomarker_code, r.lab_ref_low, r.lab_ref_high,
                                b.directionality, b.optimal_low, b.optimal_high
                         FROM lab_results r
                         LEFT JOIN biomarkers b ON b.code = r.biomarker_code
                         WHERE r.id = ?`,
                        [id],
                    );
                    if (!existing) {
                        throw httpError(404, 'Result not found');
                    }
                    const dir = inferDirectionality(existing.biomarker_code, existing.directionality);
                    const newBand = computeBand({
                        value: parsedValue.value,
                        qualifier: parsedValue.qualifier,
                        directionality: dir,
                        labRefLow: numOrNull(existing.lab_ref_low),
                        labRefHigh: numOrNull(existing.lab_ref_high),
                        optLow: numOrNull(existing.optimal_low),
                        optHigh: numOrNull(existing.optimal_high),
                    });
                    updates.push('value = ?', 'qualifier = ?', 'raw_value_text = ?', 'computed_band = ?');
                    params.push(parsedValue.value, parsedValue.qualifier, parsedValue.rawText, newBand);
                }
                params.push(id);
                const res = await db.run(
                    `UPDATE lab_results SET ${updates.join(', ')}, updated_at = CURRENT_TIMESTAMP WHERE id = ?`,
                    params,
                );
                if (!res.changes) {
                    throw httpError(404, 'Result not found');
                }
                return { status: 'updated', id };
            });
        },

        async deleteRecord(id) {
            if (mode !== 'readwrite') {
                const err = new Error('Extension is configured as read-only');
                err.statusCode = 403;
                throw err;
            }
            const flavor = await detectFlavor();
            if (flavor === 'v2') {
                const res = await db.run(
                    `UPDATE lab_panels SET deleted_at = CURRENT_TIMESTAMP, updated_at = CURRENT_TIMESTAMP WHERE id = ? AND deleted_at IS NULL`,
                    [id],
                );
                if (!res.changes) {
                    const err = new Error('Panel not found');
                    err.statusCode = 404;
                    throw err;
                }
                return { status: 'deleted', id };
            }
            const err = new Error('Soft delete requires standardized v2 blood-tests schema');
            err.statusCode = 400;
            throw err;
        },
    };
}

module.exports = {
    createBloodTestsExtension,
    parseQualifiedValue,
    computeBand,
    inferDirectionality,
};
