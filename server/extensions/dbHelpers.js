'use strict';
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const sqlite3 = require('sqlite3').verbose();
const { open } = require('sqlite');

const openHandles = new Map();

/**
 * Open (or reuse) a SQLite handle for an extension database path.
 * Multiple extensions may share one SQLite file (e.g. tom_health.db) or each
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

function isIsoDate(value) {
    return typeof value === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(value);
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

module.exports = {
    openExtensionDb,
    closeAllExtensionDbs,
    tableExists,
    tableColumns,
    computeEtag,
    sendWithEtag,
    isIsoDate,
    numOrNull,
    round,
};
