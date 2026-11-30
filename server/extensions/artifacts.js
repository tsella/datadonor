'use strict';
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { httpError, tableExists, withTransaction } = require('./dbHelpers');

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
    const exists = await tableExists(db, 'extension_artifacts');
    if (exists) {
        // Migrate legacy single-column PK (sha256) to composite (extension_id, sha256)
        // so two extensions sharing one SQLite file cannot overwrite each other's metadata.
        const cols = await db.all(`PRAGMA table_info(extension_artifacts)`);
        const pkCols = cols.filter((c) => c.pk > 0).sort((a, b) => a.pk - b.pk).map((c) => c.name);
        if (pkCols.length === 1 && pkCols[0] === 'sha256') {
            await db.exec(`
                CREATE TABLE extension_artifacts_v2 (
                    extension_id TEXT NOT NULL,
                    sha256 TEXT NOT NULL,
                    entity_type TEXT NOT NULL,
                    entity_ref TEXT NOT NULL,
                    filename TEXT,
                    mime_type TEXT NOT NULL,
                    byte_size INTEGER NOT NULL,
                    storage_relpath TEXT NOT NULL,
                    created_at TEXT DEFAULT CURRENT_TIMESTAMP,
                    PRIMARY KEY (extension_id, sha256)
                );
                INSERT OR IGNORE INTO extension_artifacts_v2
                    (extension_id, sha256, entity_type, entity_ref, filename, mime_type, byte_size, storage_relpath, created_at)
                SELECT extension_id, sha256, entity_type, entity_ref, filename, mime_type, byte_size, storage_relpath, created_at
                FROM extension_artifacts;
                DROP TABLE extension_artifacts;
                ALTER TABLE extension_artifacts_v2 RENAME TO extension_artifacts;
                CREATE INDEX IF NOT EXISTS idx_ext_artifacts_ext_ref
                    ON extension_artifacts(extension_id, entity_ref);
            `);
            return;
        }
    }

    await db.exec(`
        CREATE TABLE IF NOT EXISTS extension_artifacts (
            extension_id TEXT NOT NULL,
            sha256 TEXT NOT NULL,
            entity_type TEXT NOT NULL,
            entity_ref TEXT NOT NULL,
            filename TEXT,
            mime_type TEXT NOT NULL,
            byte_size INTEGER NOT NULL,
            storage_relpath TEXT NOT NULL,
            created_at TEXT DEFAULT CURRENT_TIMESTAMP,
            PRIMARY KEY (extension_id, sha256)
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
        throw httpError(400, 'Artifact storage is not configured for this extension');
    }
    if (!ALLOWED_MIMES.has(mimeType)) {
        throw httpError(400, `Unsupported artifact mime_type: ${mimeType}`);
    }
    if (typeof dataBase64 !== 'string' || dataBase64.length === 0) {
        throw httpError(400, 'Missing base64 data field');
    }
    const buf = Buffer.from(dataBase64, 'base64');
    if (buf.length === 0 || buf.length > MAX_ARTIFACT_BYTES) {
        throw httpError(400, `Artifact size must be between 1 byte and ${MAX_ARTIFACT_BYTES} bytes`);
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

    await withTransaction(db, async () => {
        await ensureArtifactTable(db);
        await db.run(
            `INSERT INTO extension_artifacts
                (extension_id, sha256, entity_type, entity_ref, filename, mime_type, byte_size, storage_relpath)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?)
             ON CONFLICT(extension_id, sha256) DO UPDATE SET
                entity_type = excluded.entity_type,
                entity_ref = excluded.entity_ref,
                filename = COALESCE(excluded.filename, extension_artifacts.filename)`,
            [extensionId, sha256, entityType || 'record', String(entityRef || ''), safeName, mimeType, buf.length, `${sha256}${ext}`],
        );
    });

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
    if (!artifactsDir) return null;
    if (!(await tableExists(db, 'extension_artifacts'))) return null;

    const row = await db.get(
        `SELECT * FROM extension_artifacts WHERE sha256 = ? AND extension_id = ?`,
        [sha256, extensionId],
    );
    if (!row || !row.storage_relpath) return null;

    const root = path.resolve(artifactsDir);
    const baseName = path.basename(String(row.storage_relpath));
    if (!baseName || baseName === '.' || baseName === '..') return null;
    const fullPath = path.resolve(root, baseName);
    if (!fullPath.startsWith(root + path.sep)) return null;

    let stat;
    try {
        stat = fs.statSync(fullPath);
    } catch (_) {
        return null;
    }
    if (!stat.isFile()) return null;

    const buffer = fs.readFileSync(fullPath);
    return {
        meta: {
            ...row,
            filename: sanitizeFilename(row.filename) || baseName,
        },
        buffer,
    };
}

module.exports = {
    ensureArtifactTable,
    storeArtifact,
    getArtifact,
    sanitizeFilename,
    ALLOWED_MIMES,
};
