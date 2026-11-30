'use strict';
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const sqlite3 = require('sqlite3').verbose();
const { open } = require('sqlite');

const openHandles = new Map();
const writeQueues = new WeakMap();

/**
 * Create an Error with an HTTP statusCode for clean 4xx route handling.
 */
function httpError(statusCode, message) {
    const err = new Error(message);
    err.statusCode = statusCode;
    return err;
}

/**
 * Serialize writes per SQLite handle and wrap in a safe BEGIN IMMEDIATE / COMMIT / ROLLBACK
 * transaction. Prevents `cannot start a transaction within a transaction` when multiple
 * extensions share one SQLite file, and avoids masking errors with spurious ROLLBACKs.
 */
function withTransaction(db, fn) {
    const prev = writeQueues.get(db) || Promise.resolve();
    let release;
    const gate = new Promise((resolve) => {
        release = resolve;
    });
    const tail = prev.then(() => gate);
    writeQueues.set(db, tail);

    return prev.then(async () => {
        let inTransaction = false;
        try {
            await db.exec('BEGIN IMMEDIATE');
            inTransaction = true;
            const result = await fn();
            await db.exec('COMMIT');
            inTransaction = false;
            return result;
        } catch (err) {
            if (inTransaction) {
                try {
                    await db.exec('ROLLBACK');
                } catch (_) {
                    // Preserve original error if rollback fails.
                }
            }
            throw err;
        } finally {
            release();
            if (writeQueues.get(db) === tail) {
                writeQueues.delete(db);
            }
        }
    });
}

/**
 * Open (or reuse) a SQLite handle for an extension database path.
 * Multiple extensions may share one SQLite file (e.g. health_extensions.sqlite) or each
 * point at its own file. Read-only mode opens with OPEN_READONLY and returns
 * null if the file does not exist yet.
 */
async function openExtensionDb(resolvedPath, mode = 'readwrite') {
    const cacheKey = `${resolvedPath}::${mode}`;
    if (openHandles.has(cacheKey)) {
        return openHandles.get(cacheKey);
    }

    if (mode === 'readonly') {
        if (!fs.existsSync(resolvedPath)) return null;
        const db = await open({
            filename: resolvedPath,
            driver: sqlite3.Database,
            mode: sqlite3.OPEN_READONLY,
        });
        await db.exec('PRAGMA busy_timeout = 5000');
        openHandles.set(cacheKey, db);
        return db;
    }

    fs.mkdirSync(path.dirname(resolvedPath), { recursive: true, mode: 0o700 });
    const db = await open({
        filename: resolvedPath,
        driver: sqlite3.Database,
    });
    try {
        fs.chmodSync(resolvedPath, 0o600);
    } catch (_) {
        // Best-effort on filesystems without POSIX chmod.
    }
    await db.exec('PRAGMA journal_mode = WAL');
    await db.exec('PRAGMA synchronous = NORMAL');
    await db.exec('PRAGMA busy_timeout = 5000');
    await db.exec('PRAGMA foreign_keys = ON');
    await db.exec('PRAGMA temp_store = MEMORY');

    openHandles.set(cacheKey, db);
    return db;
}

async function closeAllExtensionDbs() {
    const handles = Array.from(openHandles.values());
    openHandles.clear();
    for (const db of handles) {
        try {
            await db.close();
        } catch (_) {
            // Ignore already-closed handles during shutdown.
        }
    }
}

async function tableExists(db, tableName) {
    const row = await db.get(
        `SELECT 1 FROM sqlite_master WHERE type IN ('table','view') AND name = ? LIMIT 1`,
        [tableName],
    );
    return Boolean(row);
}

async function tableColumns(db, tableName) {
    if (!(await tableExists(db, tableName))) return new Set();
    const rows = await db.all(`PRAGMA table_info(${tableName})`);
    return new Set(rows.map((r) => r.name));
}

function computeEtag(payload) {
    const hash = crypto.createHash('sha256').update(JSON.stringify(payload)).digest('hex').slice(0, 20);
    return `"${hash}"`;
}

function sendWithEtag(request, reply, payload) {
    const etag = computeEtag(payload);
    reply.header('ETag', etag);
    reply.header('Cache-Control', 'private, no-cache');
    if (request.headers['if-none-match'] === etag) {
        return reply.status(304).send();
    }
    return reply.send(payload);
}

/**
 * Strict Gregorian YYYY-MM-DD validation (rejects impossible dates like 2026-02-31 or 9999-99-99).
 */
function isIsoDate(value) {
    if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
    const y = Number(value.slice(0, 4));
    const m = Number(value.slice(5, 7));
    const d = Number(value.slice(8, 10));
    if (y < 1900 || y > 2200 || m < 1 || m > 12 || d < 1 || d > 31) return false;
    const dt = new Date(Date.UTC(y, m - 1, d));
    return (
        dt.getUTCFullYear() === y &&
        dt.getUTCMonth() === m - 1 &&
        dt.getUTCDate() === d
    );
}

function numOrNull(value) {
    if (value === null || value === undefined || value === '') return null;
    const n = Number(value);
    return Number.isFinite(n) ? n : null;
}

function round(value, digits = 2) {
    if (value === null || value === undefined || !Number.isFinite(Number(value))) return null;
    const factor = 10 ** digits;
    return Math.round(Number(value) * factor) / factor;
}

function safeDiff(a, b, digits = 2) {
    const na = numOrNull(a);
    const nb = numOrNull(b);
    if (na === null || nb === null) return null;
    return round(na - nb, digits);
}

module.exports = {
    httpError,
    withTransaction,
    openExtensionDb,
    closeAllExtensionDbs,
    tableExists,
    tableColumns,
    computeEtag,
    sendWithEtag,
    isIsoDate,
    numOrNull,
    round,
    safeDiff,
};
