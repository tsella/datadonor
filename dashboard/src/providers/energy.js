'use strict';
/**
 * Energy out, per local day, from the watch only.
 *
 * Uses sargable `start_date >= ? AND start_date <= ?` bounds on `idx_metrics_type_date`
 * alongside exact `date(start_date, mod)` bucketing so 7–30 day queries seek directly
 * to the window instead of scanning years of historical rows.
 */
const cfg = require('../config');
const { all, text } = require('../db');
const time = require('../time');

const BASAL = 'HKQuantityTypeIdentifierBasalEnergyBurned';
const ACTIVE = 'HKQuantityTypeIdentifierActiveEnergyBurned';

/** Map of ISO day -> {basal, active, total, samples}. Days with no rows are absent. */
async function byDay(dd, off, from, to) {
  const mod = time.shiftMod(off);
  const [rawLo, rawHi] = time.sargableUtcBounds(from, to);
  const rows = await all(
    dd,
    `SELECT date(start_date, ${mod}) AS d,
            SUM(CASE WHEN data_type = '${BASAL}'  THEN CAST(value AS REAL) ELSE 0 END) AS basal,
            SUM(CASE WHEN data_type = '${ACTIVE}' THEN CAST(value AS REAL) ELSE 0 END) AS active,
            COUNT(*) AS samples
       FROM health_metrics
      WHERE data_type IN ('${BASAL}', '${ACTIVE}')
        AND start_date >= ? AND start_date <= ?
        AND source LIKE ?
        AND date(start_date, ${mod}) BETWEEN ? AND ?
      GROUP BY d
      ORDER BY d`,
    [rawLo, rawHi, cfg.energySourceLike, from, to],
  );
  const map = new Map();
  for (const r of rows) {
    const basal = Number(r.basal) || 0;
    const active = Number(r.active) || 0;
    map.set(r.d, {
      basal,
      active,
      total: basal || active ? basal + active : null,
      samples: Number(r.samples) || 0,
    });
  }
  return map;
}

/**
 * Timestamp of the newest energy sample, as an ISO string, plus its age in
 * minutes. Seeks the newest `start_date` via `idx_metrics_type_date` in O(log N)
 * and checks `MAX(end_date)` over the trailing 48h window rather than scanning
 * millions of historical rows.
 */
async function lastSample(dd, now = new Date()) {
  const newestStart = await text(
    dd,
    `SELECT start_date FROM health_metrics
      WHERE data_type = '${ACTIVE}' AND source LIKE ?
      ORDER BY start_date DESC LIMIT 1`,
    [cfg.energySourceLike],
  );
  if (!newestStart) return { at: null, lag_minutes: null };

  const startPrefix = String(newestStart).trim().slice(0, 10);
  const windowFloor = time.isValidIsoDay(startPrefix)
    ? time.addDays(startPrefix, -2)
    : '';

  const raw = windowFloor
    ? await text(
        dd,
        `SELECT MAX(end_date) FROM health_metrics
          WHERE data_type = '${ACTIVE}' AND start_date >= ? AND source LIKE ?`,
        [windowFloor, cfg.energySourceLike],
      )
    : await text(
        dd,
        `SELECT MAX(end_date) FROM health_metrics
          WHERE data_type = '${ACTIVE}' AND source LIKE ?`,
        [cfg.energySourceLike],
      );

  if (!raw) return { at: null, lag_minutes: null };
  const at = String(raw).trim().replace(/^(\d{4}-\d{2}-\d{2})\s+/, '$1T');
  const ms = time.parseTimestampMs(raw);
  const lag = Number.isFinite(ms) ? Math.round((now.getTime() - ms) / 60000) : null;
  return { at, lag_minutes: lag };
}

/** First and last local day the watch has energy for, using O(log N) index probes. */
async function coverage(dd, off) {
  const mod = time.shiftMod(off);
  const [minBasal, minActive, maxBasal, maxActive] = await Promise.all([
    text(dd, `SELECT start_date FROM health_metrics WHERE data_type = '${BASAL}' AND source LIKE ? ORDER BY start_date ASC LIMIT 1`, [cfg.energySourceLike]),
    text(dd, `SELECT start_date FROM health_metrics WHERE data_type = '${ACTIVE}' AND source LIKE ? ORDER BY start_date ASC LIMIT 1`, [cfg.energySourceLike]),
    text(dd, `SELECT start_date FROM health_metrics WHERE data_type = '${BASAL}' AND source LIKE ? ORDER BY start_date DESC LIMIT 1`, [cfg.energySourceLike]),
    text(dd, `SELECT start_date FROM health_metrics WHERE data_type = '${ACTIVE}' AND source LIKE ? ORDER BY start_date DESC LIMIT 1`, [cfg.energySourceLike]),
  ]);

  const mins = [minBasal, minActive].filter(Boolean).map((s) => String(s).trim().slice(0, 10)).filter(time.isValidIsoDay).sort();
  const maxs = [maxBasal, maxActive].filter(Boolean).map((s) => String(s).trim().slice(0, 10)).filter(time.isValidIsoDay).sort();

  if (!mins.length || !maxs.length) {
    const row = await all(
      dd,
      `SELECT MIN(date(start_date, ${mod})) AS first, MAX(date(start_date, ${mod})) AS last
         FROM health_metrics
        WHERE data_type IN ('${BASAL}', '${ACTIVE}') AND source LIKE ?`,
      [cfg.energySourceLike],
    );
    return row.length ? { first: row[0].first, last: row[0].last } : { first: null, last: null };
  }

  const [firstBounds, lastBounds] = [
    time.sargableUtcBounds(mins[0], mins[0]),
    time.sargableUtcBounds(maxs[maxs.length - 1], maxs[maxs.length - 1]),
  ];
  const [firstRow, lastRow] = await Promise.all([
    all(
      dd,
      `SELECT MIN(date(start_date, ${mod})) AS first FROM health_metrics
        WHERE data_type IN ('${BASAL}', '${ACTIVE}')
          AND start_date >= ? AND start_date <= ?
          AND source LIKE ?`,
      [firstBounds[0], firstBounds[1], cfg.energySourceLike],
    ),
    all(
      dd,
      `SELECT MAX(date(start_date, ${mod})) AS last FROM health_metrics
        WHERE data_type IN ('${BASAL}', '${ACTIVE}')
          AND start_date >= ? AND start_date <= ?
          AND source LIKE ?`,
      [lastBounds[0], lastBounds[1], cfg.energySourceLike],
    ),
  ]);

  return {
    first: (firstRow[0] && firstRow[0].first) || null,
    last: (lastRow[0] && lastRow[0].last) || null,
  };
}

module.exports = { byDay, lastSample, coverage, BASAL, ACTIVE };
