'use strict';
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

const ALLOWED_MIMES = new Set([
    'application/pdf',
    'text/csv',
    'text/plain',
    'image/jpeg',
    'image/png',
    'image/webp',
    'image/heic',
    'application/json',
]);

const MIME_EXT = {
    'application/pdf': '.pdf',
    'text/csv': '.csv',
    'text/plain': '.txt',
    'image/jpeg': '.jpg',
    'image/png': '.png',
    'image/webp': '.webp',
    'image/heic': '.heic',
    'application/json': '.json',
};

const MAX_ARTIFACT_BYTES = 25 * 1024 * 1024; // 25 MB

async function ensureArtifactTable(db) {
    await db.exec(`
        CREATE TABLE IF NOT EXISTS extension_artifacts (
            sha256 TEXT PRIMARY KEY,
            extension_id TEXT NOT NULL,
            entity_type TEXT NOT NULL,
            entity_ref TEXT NOT NULL,
            filename TEXT,
            mime_type TEXT NOT NULL,
            byte_size INTEGER NOT NULL,
            storage_relpath TEXT NOT NULL,
            created_at TEXT DEFAULT CURRENT_TIMESTAMP
        );
        CREATE INDEX IF NOT EXISTS idx_ext_artifacts_ext_ref
            ON extension_artifacts(extension_id, entity_ref);
    `);
}

function sanitizeFilename(name) {
    if (typeof name !== 'string' || !name.trim()) return null;
    return path.basename(name.trim()).replace(/[^a-zA-Z0-9._-]/g, '_').slice(0, 128);
}

async function storeArtifact({ db, artifactsDir, extensionId, entityType, entityRef, filename, mimeType, dataBase64 }) {
    if (!artifactsDir) {
        const err = new Error('Artifact storage is not configured for this extension');
        err.statusCode = 400;
        throw err;
    }
    if (!ALLOWED_MIMES.has(mimeType)) {
        const err = new Error(`Unsupported artifact mime_type: ${mimeType}`);
        err.statusCode = 400;
        throw err;
    }
    if (typeof dataBase64 !== 'string' || dataBase64.length === 0) {
        const err = new Error('Missing base64 data field');
        err.statusCode = 400;
        throw err;
    }
    const buf = Buffer.from(dataBase64, 'base64');
    if (buf.length === 0 || buf.length > MAX_ARTIFACT_BYTES) {
        const err = new Error(`Artifact size must be between 1 byte and ${MAX_ARTIFACT_BYTES} bytes`);
        err.statusCode = 400;
        throw err;
    }

    const sha256 = crypto.createHash('sha256').update(buf).digest('hex');
    const ext = MIME_EXT[mimeType] || '.bin';
    const safeName = sanitizeFilename(filename) || `${sha256}${ext}`;
    fs.mkdirSync(artifactsDir, { recursive: true, mode: 0o700 });
    const filePath = path.join(artifactsDir, `${sha256}${ext}`);

    if (!fs.existsSync(filePath)) {
        fs.writeFileSync(filePath, buf, { mode: 0o600 });
        try {
            fs.chmodSync(filePath, 0o600);
        } catch (_) {
            // Best-effort
        }
    }

    await ensureArtifactTable(db);
    await db.run(
        `INSERT INTO extension_artifacts
            (sha256, extension_id, entity_type, entity_ref, filename, mime_type, byte_size, storage_relpath)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?)
         ON CONFLICT(sha256) DO UPDATE SET
            entity_type = excluded.entity_type,
            entity_ref = excluded.entity_ref,
            filename = COALESCE(excluded.filename, extension_artifacts.filename)`,
        [sha256, extensionId, entityType || 'record', String(entityRef || ''), safeName, mimeType, buf.length, `${sha256}${ext}`],
    );

    return {
        sha256,
        extension_id: extensionId,
        entity_type: entityType || 'record',
        entity_ref: String(entityRef || ''),
        filename: safeName,
        mime_type: mimeType,
        byte_size: buf.length,
    };
}

async function getArtifact({ db, artifactsDir, extensionId, sha256 }) {
    if (!/^[a-f0-9]{64}$/.test(sha256 || '')) return null;
    const row = await db.get(
        `SELECT * FROM extension_artifacts WHERE sha256 = ? AND extension_id = ?`,
        [sha256, extensionId],
    );
    if (!row || !artifactsDir) return null;
    const fullPath = path.resolve(artifactsDir, path.basename(row.storage_relpath));
    if (!fullPath.startsWith(path.resolve(artifactsDir))) return null;
    if (!fs.existsSync(fullPath)) return null;
    const buffer = fs.readFileSync(fullPath);
    return { meta: row, buffer };
}

module.exports = {
    ensureArtifactTable,
    storeArtifact,
    getArtifact,
    ALLOWED_MIMES,
};
