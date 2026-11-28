'use strict';
/**
 * Read-only SQLite handles. The dashboard is a consumer: it never writes to
 * either database, so every handle is opened with OPEN_READONLY and a write
 * fails loudly instead of corrupting the ingest or the meal log.
 */
const sqlite3 = require('sqlite3').verbose();
const cfg = require('./config');

function open(file) {
  let resolveOpen;
  let rejectOpen;
  const openPromise = new Promise((res, rej) => {
    resolveOpen = res;
    rejectOpen = rej;
  });
  // Prevent unhandled rejection warnings when nothing queries a missing optional DB yet.
  openPromise.catch(() => {});

  const db = new sqlite3.Database(file, sqlite3.OPEN_READONLY, (err) => {
    if (err) {
      const wrapped = new Error(`cannot open ${file}: ${err.message}`, { cause: err });
      wrapped.code = err.code || 'SQLITE_CANTOPEN';
      rejectOpen(wrapped);
    } else {
      resolveOpen();
    }
  });

  /* Keep an 'error' listener attached so Node never treats asynchronous SQLITE_CANTOPEN
     events as uncaught process-fatal exceptions, while `_openPromise` ensures `all()` and
     `get()` immediately reject instead of hanging forever on an unopened handle. */
  db.on('error', (err) => {
    console.error(`[db] cannot use ${file}: ${err.message}`);
  });
  db._openPromise = openPromise;
  return db;
}

function isMissingDbError(err) {
  if (!err) return false;
  if (err.code === 'SQLITE_CANTOPEN') return true;
  const msg = String(err.message || '');
  return /SQLITE_CANTOPEN|unable to open database|no such table/i.test(msg);
}

async function all(db, sql, params = []) {
  if (db && db._openPromise) await db._openPromise;
  return new Promise((resolve, reject) => {
    db.all(sql, params, (err, rows) => (err ? reject(err) : resolve(rows || [])));
  });
}

async function get(db, sql, params = []) {
  if (db && db._openPromise) await db._openPromise;
  return new Promise((resolve, reject) => {
    db.get(sql, params, (err, row) => (err ? reject(err) : resolve(row || null)));
  });
}

/** First column of the first row, coerced to a number (null when absent). */
async function scalar(db, sql, params = []) {
  const row = await get(db, sql, params);
  if (!row) return null;
  const v = Object.values(row)[0];
  if (v === null || v === undefined || v === '') return null;
  const n = Number(v);
  return Number.isFinite(n) ? n : null;
}

/**
 * First column of the first row, as raw text. `scalar` runs `Number()` on the
 * value, so a date or a version string becomes NaN and silently reads back as
 * null. Anything that is not a number has to come through here.
 */
async function text(db, sql, params = []) {
  const row = await get(db, sql, params);
  if (!row) return null;
  const v = Object.values(row)[0];
  if (v === null || v === undefined || v === '') return null;
  return String(v);
}

/** Values as a `IN (?,?,?)` placeholder list. */
function placeholders(n) {
  return new Array(n).fill('?').join(',');
}

/* Process-lifetime handles: one read-only connection per database. */
const handles = {};
function sources() {
  if (!handles.dd) handles.dd = open(cfg.ddDb);
  if (!handles.hc) handles.hc = open(cfg.healthDb);
  return handles;
}

module.exports = { open, all, get, scalar, text, placeholders, sources, isMissingDbError, sqlite3 };
