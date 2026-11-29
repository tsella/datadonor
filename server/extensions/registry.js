'use strict';
const path = require('path');
const { openExtensionDb, closeAllExtensionDbs, sendWithEtag } = require('./dbHelpers');
const { storeArtifact, getArtifact } = require('./artifacts');
const { createDexaExtension } = require('./dexa');
const { createBloodTestsExtension } = require('./bloodTests');
const { createNutritionExtension } = require('./nutrition');

const FACTORIES = {
    dexa: createDexaExtension,
    'blood-tests': createBloodTestsExtension,
    nutrition: createNutritionExtension,
};

async function createExtensionRegistry({ config, baseDir, getCoreDb, logger }) {
    const extConfig = (config && config.extensions && typeof config.extensions === 'object')
        ? config.extensions
        : {};
    const active = new Map();

    for (const [extId, rawCfg] of Object.entries(extConfig)) {
        if (!rawCfg || rawCfg.enabled === false) continue;
        const factory = FACTORIES[extId];
        if (!factory) {
            logger.warn(`⚠️ Unknown extension "${extId}" in config.extensions — skipping.`);
            continue;
        }
        if (!rawCfg.database) {
            logger.warn(`⚠️ Extension "${extId}" has no database path configured — skipping.`);
            continue;
        }

        const mode = rawCfg.mode === 'readonly' ? 'readonly' : 'readwrite';
        const resolvedDbPath = path.resolve(baseDir, rawCfg.database);
        const artifactsDir = rawCfg.artifacts_dir
            ? path.resolve(baseDir, rawCfg.artifacts_dir)
            : path.resolve(path.dirname(resolvedDbPath), 'artifacts', extId);

        const db = await openExtensionDb(resolvedDbPath, mode);
        if (!db) {
            logger.info(`ℹ️ Extension "${extId}" datasource not present at ${resolvedDbPath} (readonly) — omitted from catalog.`);
            continue;
        }

        const ext = factory({ db, mode, artifactsDir, getCoreDb });
        await ext.init();
        ext._db = db;
        active.set(extId, ext);
        logger.info(`🧩 Extension "${extId}" active (${mode}) -> ${resolvedDbPath}`);
    }

    function registerRoutes(fastify) {
        // 1. Extension discovery catalog
        fastify.get('/api/v1/extensions', async (request, reply) => {
            const list = [];
            for (const ext of active.values()) {
                const coverage = await ext.getCoverage();
                list.push({
                    id: ext.id,
                    schema_version: ext.schemaVersion,
                    display_name: ext.displayName,
                    mode: ext.mode,
                    capabilities: ext.capabilities,
                    coverage,
                    ui_cards: ext.uiCards,
                    links: {
                        schema: `/api/v1/extensions/${ext.id}/schema`,
                        summary: `/api/v1/extensions/${ext.id}/summary`,
                        records: `/api/v1/extensions/${ext.id}/records`,
                        artifacts: `/api/v1/extensions/${ext.id}/artifacts`,
                    },
                });
            }
            return sendWithEtag(request, reply, { protocol_version: '1.0', extensions: list });
        });

        function resolveExt(extId, reply) {
            const ext = active.get(extId);
            if (!ext) {
                reply.status(404).send({ error: `Extension "${extId}" is not active on this server` });
                return null;
            }
            return ext;
        }

        // 2. Self-describing schema
        fastify.get('/api/v1/extensions/:extId/schema', async (request, reply) => {
            const ext = resolveExt(request.params.extId, reply);
            if (!ext) return;
            return sendWithEtag(request, reply, ext.getSchema());
        });

        // 3. Pre-shaped iOS card summary
        fastify.get('/api/v1/extensions/:extId/summary', async (request, reply) => {
            const ext = resolveExt(request.params.extId, reply);
            if (!ext) return;
            const payload = await ext.getSummary(request.query || {});
            return sendWithEtag(request, reply, payload);
        });

        // 4. Paginated / filtered record query
        fastify.get('/api/v1/extensions/:extId/records', async (request, reply) => {
            const ext = resolveExt(request.params.extId, reply);
            if (!ext) return;
            const payload = await ext.getRecords(request.query || {});
            return sendWithEtag(request, reply, payload);
        });

        // 5. Validated record ingest / upsert
        fastify.post('/api/v1/extensions/:extId/records', async (request, reply) => {
            const ext = resolveExt(request.params.extId, reply);
            if (!ext) return;
            const dryRun = String(request.query?.dry_run || '').toLowerCase() === 'true' || request.query?.dry_run === '1';
            try {
                const result = await ext.ingestRecord(request.body, { dryRun });
                return reply.status(dryRun ? 200 : 201).send(result);
            } catch (err) {
                const status = err.statusCode || 500;
                return reply.status(status).send({ error: err.message });
            }
        });

        // 6. In-place record correction
        fastify.patch('/api/v1/extensions/:extId/records/:id', async (request, reply) => {
            const ext = resolveExt(request.params.extId, reply);
            if (!ext) return;
            try {
                const result = await ext.patchRecord(request.params.id, request.body || {});
                return reply.send(result);
            } catch (err) {
                return reply.status(err.statusCode || 500).send({ error: err.message });
            }
        });

        // 7. Soft delete
        fastify.delete('/api/v1/extensions/:extId/records/:id', async (request, reply) => {
            const ext = resolveExt(request.params.extId, reply);
            if (!ext) return;
            try {
                const result = await ext.deleteRecord(request.params.id);
                return reply.send(result);
            } catch (err) {
                return reply.status(err.statusCode || 500).send({ error: err.message });
            }
        });

        // 8. Content-addressed artifact upload & retrieval
        fastify.post('/api/v1/extensions/:extId/artifacts', async (request, reply) => {
            const ext = resolveExt(request.params.extId, reply);
            if (!ext) return;
            if (ext.mode !== 'readwrite') {
                return reply.status(403).send({ error: 'Extension is configured as read-only' });
            }
            const body = request.body || {};
            try {
                const stored = await storeArtifact({
                    db: ext._db,
                    artifactsDir: ext.artifactsDir,
                    extensionId: ext.id,
                    entityType: body.entity_type,
                    entityRef: body.entity_ref,
                    filename: body.filename,
                    mimeType: body.mime_type,
                    dataBase64: body.data_base64,
                });
                return reply.status(201).send(stored);
            } catch (err) {
                return reply.status(err.statusCode || 500).send({ error: err.message });
            }
        });

        fastify.get('/api/v1/extensions/:extId/artifacts/:sha256', async (request, reply) => {
            const ext = resolveExt(request.params.extId, reply);
            if (!ext) return;
            const found = await getArtifact({
                db: ext._db,
                artifactsDir: ext.artifactsDir,
                extensionId: ext.id,
                sha256: request.params.sha256,
            });
            if (!found) {
                return reply.status(404).send({ error: 'Artifact not found' });
            }
            reply.header('Content-Type', found.meta.mime_type);
            if (found.meta.filename) {
                reply.header('Content-Disposition', `inline; filename="${found.meta.filename}"`);
            }
            return reply.send(found.buffer);
        });
    }

    return {
        active,
        registerRoutes,
        closeAll: closeAllExtensionDbs,
    };
}

module.exports = { createExtensionRegistry };
