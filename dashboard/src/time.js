'use strict';
/**
 * Travel-aware local time — a direct port of the rules in `meal_macros.py`, so
 * the dashboard buckets days EXACTLY like the reference scripts.
 */
const cfg = require('./config');

const TZ_DESIGNATOR = /(?:Z|[+-]\d{2}:?\d{2})$/i;
const ISO_DAY = /^(\d{4})-(\d{2})-(\d{2})$/;

/**
 * Strict Gregorian calendar day validation (`YYYY-MM-DD`, years 1900..2200).
 * Rejects impossible dates (`2026-02-31`, `2026-99-99`) that V8 Date either
 * silently rolls forward or turns into NaN, and bounds years well below 9999
 * so `toISOString().slice(0, 10)` never produces `+010000-01`.
 */
function isValidIsoDay(value) {
  if (typeof value !== 'string') return false;
  const match = ISO_DAY.exec(value);
  if (!match) return false;
  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  if (year < 1900 || year > 2200) return false;
  const d = new Date(Date.UTC(year, month - 1, day));
  return (
    d.getUTCFullYear() === year &&
    d.getUTCMonth() === month - 1 &&
    d.getUTCDate() === day
  );
}

/**
 * Parse a stored HealthKit timestamp into epoch milliseconds (NaN if invalid).
 * Appends 'Z' only when the timestamp carries no explicit timezone designator
 * (Z, +HH:MM, -HH:MM, +HHMM, -HHMM), so non-UTC offsets never turn into NaN.
 */
function parseTimestampMs(raw) {
  if (raw === null || raw === undefined) return NaN;
  let s = String(raw).trim();
  if (!s) return NaN;
  s = s.replace(/^(\d{4}-\d{2}-\d{2})\s+/, '$1T');
  s = s.replace(/\s+([+-]\d{2}:?\d{2}|Z)$/i, '$1');
  s = s.replace(/([+-]\d{2})(\d{2})$/, '$1:$2');
  if (!TZ_DESIGNATOR.test(s)) s += 'Z';
  return Date.parse(s);
}

/**
 * Convert Intl.DateTimeFormat parts to a UTC epoch millisecond timestamp.
 * If an older ICU build ever emits hour "24" for midnight, advance the day
 * rather than wrapping back to 00:00 of the same day.
 */
function partsToUtcMs(p) {
  const year = Number(p.year);
  const month = Number(p.month);
  const day = Number(p.day);
  const hour = Number(p.hour);
  const minute = Number(p.minute);
  const second = Number(p.second);
  if (hour === 24) {
    return Date.UTC(year, month - 1, day + 1, 0, minute, second);
  }
  return Date.UTC(year, month - 1, day, hour, minute, second);
}

/** Offset of `tzName` at a given UTC instant, in minutes (null if unknown). */
function tzOffsetMinutes(tzName, utcDate) {
  try {
    const secMs = Math.floor(utcDate.getTime() / 1000) * 1000;
    const dtf = new Intl.DateTimeFormat('en-US', {
      timeZone: tzName,
      hourCycle: 'h23',
      year: 'numeric', month: '2-digit', day: '2-digit',
      hour: '2-digit', minute: '2-digit', second: '2-digit',
    });
    const p = {};
    for (const part of dtf.formatToParts(new Date(secMs))) p[part.type] = part.value;
    const asUTC = partsToUtcMs(p);
    return (asUTC - secMs) / 60000;
  } catch (err) {
    return null;
  }
}

/**
 * Interpret a naive wall clock (`2026-09-20T20:20:00`) as local time in a named
 * zone and return the UTC instant. Resolved iteratively because the offset
 * itself depends on the instant (DST).
 */
function zonedWallToUtc(naive, tzName) {
  const [datePart, timePart = '00:00:00'] = String(naive).replace(' ', 'T').split('T');
  const [Y, M, D] = datePart.split('-').map(Number);
  const [h, m, s = 0] = timePart.split(':').map(Number);
  let guess = Date.UTC(Y, M - 1, D, h, m, s);
  for (let i = 0; i < 3; i += 1) {
    const off = tzOffsetMinutes(tzName, new Date(guess));
    if (off === null) return null;
    const next = Date.UTC(Y, M - 1, D, h, m, s) - off * 60000;
    if (next === guess) break;
    guess = next;
  }
  return new Date(guess);
}

/** Arrival instant for a travel row, in UTC. */
function arrivalInstantUtc(row) {
  if (!row || !row.arrival_local) return null;
  const tz = row.direction === 'outbound' ? row.timezone_dest : row.timezone_home;
  return zonedWallToUtc(row.arrival_local, tz || row.timezone_home || cfg.defaultTz);
}

/** The timezone active at `now`, given the travel rows. */
function activeTimezone(rows, now = new Date()) {
  const landed = [];
  for (const row of rows || []) {
    const instant = arrivalInstantUtc(row);
    if (instant && instant.getTime() <= now.getTime()) {
      const tz = row.direction === 'outbound' ? row.timezone_dest : row.timezone_home;
      landed.push([instant.getTime(), tz || cfg.defaultTz]);
    }
  }
  if (!landed.length) return cfg.defaultTz;
  landed.sort((a, b) => a[0] - b[0]);
  return landed[landed.length - 1][1];
}

/**
 * Offset of a timezone at an instant in hours (preserving half/quarter-hour
 * zones such as +5.5 for Asia/Kolkata and +5.75 for Asia/Kathmandu; defaults to
 * 0 UTC rather than -4 EDT if `tzName` is invalid).
 */
function offsetHoursFor(tzName, at = new Date()) {
  const mins = tzOffsetMinutes(tzName, at);
  if (mins === null) return 0;
  return Math.round((mins / 60) * 100) / 100;
}

/**
 * SQLite modifier that shifts a stored UTC timestamp into the local day using
 * exact minutes (e.g. `'+330 minutes'`), preserving half-hour and 45-minute IANA
 * zones while remaining compatible with integer-hour callers (`off = 0, 2, -4`).
 */
function shiftMod(off) {
  const totalMinutes = Math.round(Number(off || 0) * 60);
  const sign = totalMinutes >= 0 ? '+' : '-';
  return `'${sign}${Math.abs(totalMinutes)} minutes'`;
}

/**
 * Coarse sargable `start_date` bounds (`[lo, hi]`) padded by ±2 days around
 * `[from, to]`. Allows SQLite to seek `idx_metrics_type_date (data_type, start_date)`
 * directly instead of scanning years of history before evaluating `date(start_date, mod)`.
 */
function sargableUtcBounds(from, to) {
  return [addDays(from, -2), `${addDays(to, 2)}~`];
}

/** Current calendar date at the given hour offset. */
function todayLocal(off, at = new Date()) {
  return new Date(at.getTime() + Number(off || 0) * 3600000).toISOString().slice(0, 10);
}

function addDays(iso, n) {
  const d = new Date(`${iso}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
}

function rangeDays(from, to) {
  if (!isValidIsoDay(from) || !isValidIsoDay(to)) return NaN;
  return Math.round((Date.parse(`${to}T00:00:00Z`) - Date.parse(`${from}T00:00:00Z`)) / 86400000) + 1;
}

function daysBetween(from, to) {
  const count = rangeDays(from, to);
  if (!Number.isFinite(count) || count <= 0) return [];
  const out = new Array(count);
  for (let i = 0; i < count; i += 1) {
    out[i] = addDays(from, i);
  }
  return out;
}

/** ISO-8601 week key, e.g. `2026-W41`. */
function isoWeek(iso) {
  const d = new Date(`${iso}T00:00:00Z`);
  const day = (d.getUTCDay() + 6) % 7;
  d.setUTCDate(d.getUTCDate() - day + 3);
  const firstThu = new Date(Date.UTC(d.getUTCFullYear(), 0, 4));
  const firstDay = (firstThu.getUTCDay() + 6) % 7;
  firstThu.setUTCDate(firstThu.getUTCDate() - firstDay + 3);
  const week = 1 + Math.round((d - firstThu) / (7 * 86400000));
  return `${d.getUTCFullYear()}-W${String(week).padStart(2, '0')}`;
}

module.exports = {
  isValidIsoDay,
  parseTimestampMs,
  partsToUtcMs,
  tzOffsetMinutes,
  zonedWallToUtc,
  arrivalInstantUtc,
  activeTimezone,
  offsetHoursFor,
  shiftMod,
  sargableUtcBounds,
  todayLocal,
  addDays,
  daysBetween,
  rangeDays,
  isoWeek,
  ISO_DAY,
};
