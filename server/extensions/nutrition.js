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

const VALID_MEALS = new Set(['breakfast', 'lunch', 'dinner', 'snack', 'pre_workout', 'post_workout']);
const VALID_SOURCES = new Set(['photo', 'text', 'label', 'manual', 'library']);
const VALID_CONFIDENCE = new Set(['high', 'medium', 'low']);

function todayIsoLocal() {
    const now = new Date();
    const y = now.getFullYear();
    const m = String(now.getMonth() + 1).padStart(2, '0');
    const d = String(now.getDate()).padStart(2, '0');
    return `${y}-${m}-${d}`;
}

function addDaysIso(iso, deltaDays) {
    const [y, m, d] = iso.split('-').map(Number);
    const dt = new Date(Date.UTC(y, m - 1, d + deltaDays));
    return dt.toISOString().slice(0, 10);
}

function createNutritionExtension({ db, mode, artifactsDir }) {
    async function init() {
        if (mode !== 'readwrite') return;
        await ensureArtifactTable(db);
        const hasMeals = await tableExists(db, 'meal_log');
        if (!hasMeals) {
            await db.exec(`
                CREATE TABLE IF NOT EXISTS food_library (
                    id TEXT PRIMARY KEY,
                    canonical_name TEXT NOT NULL UNIQUE,
                    default_kcal REAL NOT NULL,
                    default_protein_g REAL NOT NULL,
                    default_carbs_g REAL NOT NULL,
                    default_fat_g REAL NOT NULL,
                    default_fiber_g REAL DEFAULT 0,
                    times_used INTEGER DEFAULT 0,
                    updated_at TEXT DEFAULT CURRENT_TIMESTAMP
                );
                CREATE TABLE IF NOT EXISTS meal_log (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    client_entry_uuid TEXT UNIQUE,
                    day DATE NOT NULL,
                    eaten_at TEXT,
                    logged_at TEXT NOT NULL,
                    meal TEXT NOT NULL CHECK (meal IN ('breakfast','lunch','dinner','snack','pre_workout','post_workout')),
                    food_id TEXT REFERENCES food_library(id),
                    quantity REAL NOT NULL DEFAULT 1.0,
                    description TEXT NOT NULL,
                    kcal REAL NOT NULL,
                    kcal_low REAL,
                    kcal_high REAL,
                    protein_g REAL DEFAULT 0,
                    carbs_g REAL DEFAULT 0,
                    fat_g REAL DEFAULT 0,
                    fiber_g REAL,
                    saturated_fat_g REAL,
                    sodium_mg REAL,
                    alcohol_g REAL,
                    macros_complete INTEGER NOT NULL DEFAULT 1,
                    source TEXT NOT NULL DEFAULT 'photo' CHECK (source IN ('photo','text','label','manual','library')),
                    confidence TEXT NOT NULL DEFAULT 'medium' CHECK (confidence IN ('high','medium','low')),
                    image_path TEXT,
                    artifact_sha256 TEXT,
                    notes TEXT,
                    updated_at TEXT DEFAULT CURRENT_TIMESTAMP,
                    deleted_at TEXT
                );
                CREATE INDEX IF NOT EXISTS idx_meal_log_day ON meal_log(day);
            `);
        }
        const hasTargets = await tableExists(db, 'daily_targets');
        if (!hasTargets) {
            await db.exec(`
                CREATE TABLE IF NOT EXISTS daily_targets (
                    day DATE PRIMARY KEY,
                    local_tz TEXT,
                    weight_kg REAL, weight_avg7 REAL, weight_used REAL, weight_stale_days INTEGER,
                    bmr REAL, bmr_method TEXT,
                    tdee REAL, tdee_source TEXT, tdee_eb REAL, tdee_watch REAL,
                    eb_days INTEGER, deficit_kcal REAL,
                    reco_label TEXT, session_kcal_est REAL, addback_kcal REAL,
                    target_kcal REAL, protein_g REAL, fat_g REAL, carbs_g REAL,
                    actual_in_kcal REAL, actual_out_kcal REAL,
                    finalized_in_kcal REAL, finalized_out_kcal REAL,
                    finalized INTEGER DEFAULT 0,
                    computed_at TEXT,
                    offset_hours INTEGER, out_lag_minutes REAL
                );
            `);
        }
    }

    async function mealFilterSql() {
        const cols = await tableColumns(db, 'meal_log');
        return cols.has('deleted_at') ? 'deleted_at IS NULL' : '1=1';
    }

    return {
        id: 'nutrition',
        schemaVersion: '1.0.0',
        displayName: 'Nutrition & Macro Targets',
        mode,
        artifactsDir,
        capabilities: ['read', ...(mode === 'readwrite' ? ['write', 'artifacts'] : []), 'daily_targets', 'timeseries'],
        uiCards: [
            {
                card_id: 'nutrition.daily_macros',
                title: 'Nutrition & Macros',
                subtitle: 'Daily intake vs adaptive TDEE targets & 7d adherence',
                renderer: 'native',
            },
        ],
        init,

        async getCoverage() {
            if (!(await tableExists(db, 'meal_log'))) {
                return { first_date: null, last_date: null, record_count: 0, days_logged: 0 };
            }
            const whereNotDeleted = await mealFilterSql();
            const row = await db.get(
                `SELECT MIN(day) AS first_date, MAX(day) AS last_date,
                        COUNT(*) AS record_count, COUNT(DISTINCT day) AS days_logged
                   FROM meal_log WHERE ${whereNotDeleted}`,
            );
            return {
                first_date: row?.first_date || null,
                last_date: row?.last_date || null,
                record_count: Number(row?.record_count || 0),
                days_logged: Number(row?.days_logged || 0),
                last_updated_at: row?.last_date || null,
            };
        },

        getSchema() {
            return {
                extension_id: 'nutrition',
                schema_version: '1.0.0',
                enums: {
                    meal: Array.from(VALID_MEALS),
                    source: Array.from(VALID_SOURCES),
                    confidence: Array.from(VALID_CONFIDENCE),
                },
                entities: {
                    meals: {
                        type: 'object',
                        required: ['day', 'meal', 'description', 'kcal'],
                        properties: {
                            client_entry_uuid: { type: 'string' },
                            day: { type: 'string', format: 'date' },
                            eaten_at: { type: 'string' },
                            meal: { type: 'string', enum: Array.from(VALID_MEALS) },
                            description: { type: 'string' },
                            kcal: { type: 'number', minimum: 0 },
                            kcal_low: { type: 'number' },
                            kcal_high: { type: 'number' },
                            protein_g: { type: 'number', minimum: 0 },
                            carbs_g: { type: 'number', minimum: 0 },
                            fat_g: { type: 'number', minimum: 0 },
                            fiber_g: { type: 'number', minimum: 0 },
                            saturated_fat_g: { type: 'number', minimum: 0 },
                            macros_complete: { type: 'boolean' },
                            source: { type: 'string', enum: Array.from(VALID_SOURCES) },
                            confidence: { type: 'string', enum: Array.from(VALID_CONFIDENCE) },
                            artifact_sha256: { type: 'string' },
                            notes: { type: 'string' },
                        },
                    },
                    daily_targets: {
                        type: 'object',
                        required: ['day', 'target_kcal', 'protein_g', 'carbs_g', 'fat_g'],
                        properties: {
                            day: { type: 'string', format: 'date' },
                            target_kcal: { type: 'number' },
                            protein_g: { type: 'number' },
                            carbs_g: { type: 'number' },
                            fat_g: { type: 'number' },
                            tdee: { type: 'number' },
                            addback_kcal: { type: 'number' },
                            deficit_kcal: { type: 'number' },
                            reco_label: { type: 'string' },
                        },
                    },
                },
            };
        },

        async getSummary(query = {}) {
            if (!(await tableExists(db, 'meal_log'))) {
                return { extension_id: 'nutrition', day: todayIsoLocal(), today: null, target: null, meals: [], rolling_7d: null };
            }
            const whereNotDeleted = await mealFilterSql();
            let day = isIsoDate(query.day) ? query.day : null;
            if (!day) {
                const today = todayIsoLocal();
                const hasToday = await db.get(`SELECT 1 FROM meal_log WHERE day = ? AND ${whereNotDeleted} LIMIT 1`, [today]);
                if (hasToday) {
                    day = today;
                } else {
                    const latest = await db.get(`SELECT MAX(day) AS d FROM meal_log WHERE ${whereNotDeleted}`);
                    day = latest?.d || today;
                }
            }

            const meals = await db.all(
                `SELECT * FROM meal_log WHERE day = ? AND ${whereNotDeleted} ORDER BY logged_at ASC, id ASC`,
                [day],
            );
            const totals = meals.reduce(
                (acc, m) => ({
                    kcal: acc.kcal + (Number(m.kcal) || 0),
                    protein_g: acc.protein_g + (Number(m.protein_g) || 0),
                    carbs_g: acc.carbs_g + (Number(m.carbs_g) || 0),
                    fat_g: acc.fat_g + (Number(m.fat_g) || 0),
                    meals: acc.meals + 1,
                }),
                { kcal: 0, protein_g: 0, carbs_g: 0, fat_g: 0, meals: 0 },
            );

            let target = null;
            if (await tableExists(db, 'daily_targets')) {
                const tRow = await db.get(`SELECT * FROM daily_targets WHERE day = ?`, [day]);
                if (tRow) {
                    target = {
                        day: tRow.day,
                        target_kcal: round(numOrNull(tRow.target_kcal), 0),
                        protein_g: round(numOrNull(tRow.protein_g), 0),
                        carbs_g: round(numOrNull(tRow.carbs_g), 0),
                        fat_g: round(numOrNull(tRow.fat_g), 0),
                        tdee: round(numOrNull(tRow.tdee), 0),
                        addback_kcal: round(numOrNull(tRow.addback_kcal), 0),
                        deficit_kcal: round(numOrNull(tRow.deficit_kcal), 0),
                        reco_label: tRow.reco_label || null,
                        finalized: Number(tRow.finalized || 0) === 1,
                    };
                }
            }

            // Rolling 7-day adherence ending on `day`
            const from7 = addDaysIso(day, -6);
            const dayRows = await db.all(
                `SELECT day, SUM(kcal) AS kcal, SUM(protein_g) AS p, SUM(carbs_g) AS c, SUM(fat_g) AS f
                   FROM meal_log
                  WHERE day BETWEEN ? AND ? AND ${whereNotDeleted}
                  GROUP BY day ORDER BY day ASC`,
                [from7, day],
            );
            const targets7 = (await tableExists(db, 'daily_targets'))
                ? await db.all(`SELECT day, target_kcal, protein_g FROM daily_targets WHERE day BETWEEN ? AND ?`, [from7, day])
                : [];
            const target7Map = new Map(targets7.map((t) => [t.day, t]));

            let proteinHitDays = 0;
            let kcalUnderDays = 0;
            let pairedDays = 0;
            let sumKcal = 0;
            let sumP = 0;
            for (const d of dayRows) {
                sumKcal += Number(d.kcal) || 0;
                sumP += Number(d.p) || 0;
                const t = target7Map.get(d.day);
                if (t && t.target_kcal !== null) {
                    pairedDays += 1;
                    if (Number(d.p) >= Number(t.protein_g || 0)) proteinHitDays += 1;
                    if (Number(d.kcal) <= Number(t.target_kcal)) kcalUnderDays += 1;
                }
            }

            return {
                extension_id: 'nutrition',
                day,
                today: {
                    kcal: round(totals.kcal, 0),
                    protein_g: round(totals.protein_g, 1),
                    carbs_g: round(totals.carbs_g, 1),
                    fat_g: round(totals.fat_g, 1),
                    meal_count: totals.meals,
                },
                target,
                remaining: target
                    ? {
                        kcal: round((target.target_kcal || 0) - totals.kcal, 0),
                        protein_g: round((target.protein_g || 0) - totals.protein_g, 1),
                        carbs_g: round((target.carbs_g || 0) - totals.carbs_g, 1),
                        fat_g: round((target.fat_g || 0) - totals.fat_g, 1),
                    }
                    : null,
                meals: meals.map((m) => ({
                    id: String(m.id),
                    day: m.day,
                    logged_at: m.logged_at,
                    meal: m.meal || 'snack',
                    description: m.description,
                    kcal: round(m.kcal, 0),
                    protein_g: round(m.protein_g, 1),
                    carbs_g: round(m.carbs_g, 1),
                    fat_g: round(m.fat_g, 1),
                    source: m.source || 'text',
                    confidence: m.confidence || 'medium',
                    notes: m.notes || null,
                })),
                rolling_7d: {
                    from: from7,
                    to: day,
                    days_logged: dayRows.length,
                    paired_target_days: pairedDays,
                    protein_hit_days: proteinHitDays,
                    kcal_under_days: kcalUnderDays,
                    avg_kcal: dayRows.length ? round(sumKcal / dayRows.length, 0) : null,
                    avg_protein_g: dayRows.length ? round(sumP / dayRows.length, 1) : null,
                    daily_series: dayRows.map((d) => ({
                        day: d.day,
                        kcal: round(d.kcal, 0),
                        protein_g: round(d.p, 1),
                        target_kcal: target7Map.has(d.day) ? round(target7Map.get(d.day).target_kcal, 0) : null,
                    })),
                },
            };
        },

        async getRecords(query = {}) {
            const entity = query.entity || 'meals';
            if (entity === 'daily_targets') {
                if (!(await tableExists(db, 'daily_targets'))) {
                    return { extension_id: 'nutrition', entity: 'daily_targets', count: 0, records: [] };
                }
                const params = [];
                const clauses = [];
                if (isIsoDate(query.from)) { clauses.push('day >= ?'); params.push(query.from); }
                if (isIsoDate(query.to)) { clauses.push('day <= ?'); params.push(query.to); }
                const where = clauses.length ? `WHERE ${clauses.join(' AND ')}` : '';
                const rows = await db.all(`SELECT * FROM daily_targets ${where} ORDER BY day DESC`, params);
                return { extension_id: 'nutrition', entity: 'daily_targets', count: rows.length, records: rows };
            }

            if (!(await tableExists(db, 'meal_log'))) {
                return { extension_id: 'nutrition', entity: 'meals', count: 0, records: [] };
            }
            const whereNotDeleted = await mealFilterSql();
            const clauses = [whereNotDeleted];
            const params = [];
            if (isIsoDate(query.day)) { clauses.push('day = ?'); params.push(query.day); }
            if (isIsoDate(query.from)) { clauses.push('day >= ?'); params.push(query.from); }
            if (isIsoDate(query.to)) { clauses.push('day <= ?'); params.push(query.to); }
            const limit = Math.min(Math.max(Number(query.limit) || 200, 1), 1000);
            params.push(limit);
            const rows = await db.all(
                `SELECT * FROM meal_log WHERE ${clauses.join(' AND ')} ORDER BY day DESC, logged_at DESC LIMIT ?`,
                params,
            );
            return { extension_id: 'nutrition', entity: 'meals', count: rows.length, records: rows };
        },

        async ingestRecord(body, { dryRun = false } = {}) {
            if (mode !== 'readwrite') {
                const err = new Error('Extension is configured as read-only');
                err.statusCode = 403;
                throw err;
            }
            await init();

            if (body && body.entity === 'daily_targets') {
                if (!isIsoDate(body.day)) {
                    const err = new Error('daily_targets requires ISO day (YYYY-MM-DD)');
                    err.statusCode = 400;
                    throw err;
                }
                const targetKcal = numOrNull(body.target_kcal);
                const proteinG = numOrNull(body.protein_g);
                const carbsG = numOrNull(body.carbs_g);
                const fatG = numOrNull(body.fat_g);
                if ([targetKcal, proteinG, carbsG, fatG].some((v) => v === null)) {
                    const err = new Error('daily_targets requires numeric target_kcal, protein_g, carbs_g, fat_g');
                    err.statusCode = 400;
                    throw err;
                }
                if (dryRun) return { dry_run: true, valid: true, entity: 'daily_targets', day: body.day };
                await db.run(
                    `INSERT INTO daily_targets
                        (day, target_kcal, protein_g, carbs_g, fat_g, tdee, addback_kcal, deficit_kcal, reco_label, computed_at)
                     VALUES (?,?,?,?,?,?,?,?,?,CURRENT_TIMESTAMP)
                     ON CONFLICT(day) DO UPDATE SET
                        target_kcal=excluded.target_kcal, protein_g=excluded.protein_g,
                        carbs_g=excluded.carbs_g, fat_g=excluded.fat_g,
                        tdee=COALESCE(excluded.tdee, daily_targets.tdee),
                        addback_kcal=COALESCE(excluded.addback_kcal, daily_targets.addback_kcal),
                        deficit_kcal=COALESCE(excluded.deficit_kcal, daily_targets.deficit_kcal),
                        reco_label=COALESCE(excluded.reco_label, daily_targets.reco_label),
                        computed_at=CURRENT_TIMESTAMP`,
                    [body.day, targetKcal, proteinG, carbsG, fatG, numOrNull(body.tdee), numOrNull(body.addback_kcal), numOrNull(body.deficit_kcal), body.reco_label || null],
                );
                return { status: 'upserted', entity: 'daily_targets', day: body.day };
            }

            // Meal entry ingest
            let day;
            if (body?.day === undefined || body?.day === null || body?.day === '') {
                day = todayIsoLocal();
            } else if (isIsoDate(body.day)) {
                day = body.day;
            } else {
                throw httpError(400, 'day must be a valid ISO date (YYYY-MM-DD)');
            }
            const meal = typeof body?.meal === 'string' ? body.meal.trim().toLowerCase() : 'snack';
            const source = typeof body?.source === 'string' ? body.source.trim().toLowerCase() : 'manual';
            const confidence = typeof body?.confidence === 'string' ? body.confidence.trim().toLowerCase() : 'medium';
            const description = typeof body?.description === 'string' ? body.description.trim() : '';
            const kcal = numOrNull(body?.kcal);

            if (!description || kcal === null || kcal < 0) {
                const err = new Error('Meal entry requires non-empty description and numeric kcal >= 0');
                err.statusCode = 400;
                throw err;
            }
            if (!VALID_MEALS.has(meal)) {
                const err = new Error(`Invalid meal slot: ${meal}. Allowed: ${Array.from(VALID_MEALS).join(', ')}`);
                err.statusCode = 422;
                throw err;
            }
            if (!VALID_SOURCES.has(source)) {
                const err = new Error(`Invalid source: ${source}. Allowed: ${Array.from(VALID_SOURCES).join(', ')}`);
                err.statusCode = 422;
                throw err;
            }
            if (!VALID_CONFIDENCE.has(confidence)) {
                const err = new Error(`Invalid confidence: ${confidence}. Allowed: ${Array.from(VALID_CONFIDENCE).join(', ')}`);
                err.statusCode = 422;
                throw err;
            }

            const p = numOrNull(body.protein_g) ?? 0;
            const c = numOrNull(body.carbs_g) ?? 0;
            const f = numOrNull(body.fat_g) ?? 0;
            const macrosComplete = body.macros_complete === false || (kcal > 50 && p === 0 && c === 0 && f === 0) ? 0 : 1;
            const clientUuid = body.client_entry_uuid || crypto.randomUUID();
            const loggedAt = body.logged_at || new Date().toISOString();

            if (dryRun) {
                return { dry_run: true, valid: true, day, meal, kcal, macros_complete: macrosComplete === 1 };
            }

            const cols = await tableColumns(db, 'meal_log');
            return await withTransaction(db, async () => {
                if (cols.has('client_entry_uuid')) {
                    const res = await db.run(
                        `INSERT INTO meal_log
                            (client_entry_uuid, day, eaten_at, logged_at, meal, description, kcal, kcal_low, kcal_high,
                             protein_g, carbs_g, fat_g, fiber_g, saturated_fat_g, sodium_mg, alcohol_g,
                             macros_complete, source, confidence, artifact_sha256, notes, updated_at, deleted_at)
                         VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,CURRENT_TIMESTAMP,NULL)
                         ON CONFLICT(client_entry_uuid) DO UPDATE SET
                            day=excluded.day, meal=excluded.meal, description=excluded.description,
                            kcal=excluded.kcal, protein_g=excluded.protein_g, carbs_g=excluded.carbs_g, fat_g=excluded.fat_g,
                            macros_complete=excluded.macros_complete, source=excluded.source, confidence=excluded.confidence,
                            notes=excluded.notes, updated_at=CURRENT_TIMESTAMP, deleted_at=NULL`,
                        [
                            clientUuid, day, body.eaten_at || loggedAt, loggedAt, meal, description, kcal,
                            numOrNull(body.kcal_low), numOrNull(body.kcal_high), p, c, f,
                            numOrNull(body.fiber_g), numOrNull(body.saturated_fat_g), numOrNull(body.sodium_mg), numOrNull(body.alcohol_g),
                            macrosComplete, source, confidence, body.artifact_sha256 || null, body.notes || null,
                        ],
                    );
                    const row = await db.get(`SELECT id FROM meal_log WHERE client_entry_uuid = ?`, [clientUuid]);
                    return { status: 'upserted', id: String(row?.id || res.lastID), client_entry_uuid: clientUuid, day };
                }

                const res = await db.run(
                    `INSERT INTO meal_log (day, logged_at, meal, description, kcal, protein_g, carbs_g, fat_g, source, confidence, image_path, notes)
                     VALUES (?,?,?,?,?,?,?,?,?,?,?,?)`,
                    [day, loggedAt, meal, description, kcal, p, c, f, source, confidence, body.image_path || null, body.notes || null],
                );
                return { status: 'created', id: String(res.lastID), day };
            });
        },

        async patchRecord(id, body) {
            if (mode !== 'readwrite') {
                throw httpError(403, 'Extension is configured as read-only');
            }
            if (!body || typeof body !== 'object') {
                throw httpError(400, 'Request body must be a JSON object');
            }
            const cols = await tableColumns(db, 'meal_log');
            const updates = [];
            const params = [];
            let macroFieldChanged = false;

            if (Object.hasOwn(body, 'day') && cols.has('day')) {
                if (!isIsoDate(body.day)) throw httpError(400, 'day must be an ISO date (YYYY-MM-DD)');
                updates.push('day = ?');
                params.push(body.day);
            }
            if (Object.hasOwn(body, 'meal') && cols.has('meal')) {
                if (!VALID_MEALS.has(body.meal)) {
                    throw httpError(422, `Invalid meal: ${body.meal}. Allowed: ${Array.from(VALID_MEALS).join(', ')}`);
                }
                updates.push('meal = ?');
                params.push(body.meal);
            }
            if (Object.hasOwn(body, 'description') && cols.has('description')) {
                const desc = typeof body.description === 'string' ? body.description.trim() : '';
                if (!desc) throw httpError(400, 'description must be a non-empty string');
                updates.push('description = ?');
                params.push(desc);
            }
            for (const numCol of ['kcal', 'protein_g', 'carbs_g', 'fat_g']) {
                if (Object.hasOwn(body, numCol) && cols.has(numCol)) {
                    const n = numOrNull(body[numCol]);
                    if (n === null || n < 0) {
                        throw httpError(400, `${numCol} must be a non-negative number`);
                    }
                    updates.push(`${numCol} = ?`);
                    params.push(n);
                    macroFieldChanged = true;
                }
            }
            if (Object.hasOwn(body, 'confidence') && cols.has('confidence')) {
                if (!VALID_CONFIDENCE.has(body.confidence)) {
                    throw httpError(422, `Invalid confidence: ${body.confidence}. Allowed: ${Array.from(VALID_CONFIDENCE).join(', ')}`);
                }
                updates.push('confidence = ?');
                params.push(body.confidence);
            }
            if (Object.hasOwn(body, 'notes') && cols.has('notes')) {
                updates.push('notes = ?');
                params.push(body.notes === null ? null : String(body.notes));
            }
            if (!updates.length) {
                throw httpError(400, 'No patchable fields provided');
            }

            const whereNotDeleted = cols.has('deleted_at') ? 'AND deleted_at IS NULL' : '';
            return await withTransaction(db, async () => {
                if (macroFieldChanged && cols.has('macros_complete')) {
                    const current = await db.get(
                        `SELECT kcal, protein_g, carbs_g, fat_g FROM meal_log WHERE id = ? ${whereNotDeleted}`,
                        [id],
                    );
                    if (!current) throw httpError(404, 'Meal entry not found');
                    const effKcal = Object.hasOwn(body, 'kcal') ? numOrNull(body.kcal) : (numOrNull(current.kcal) ?? 0);
                    const effP = Object.hasOwn(body, 'protein_g') ? numOrNull(body.protein_g) : (numOrNull(current.protein_g) ?? 0);
                    const effC = Object.hasOwn(body, 'carbs_g') ? numOrNull(body.carbs_g) : (numOrNull(current.carbs_g) ?? 0);
                    const effF = Object.hasOwn(body, 'fat_g') ? numOrNull(body.fat_g) : (numOrNull(current.fat_g) ?? 0);
                    const macrosComplete = (effKcal > 50 && effP === 0 && effC === 0 && effF === 0) ? 0 : 1;
                    updates.push('macros_complete = ?');
                    params.push(macrosComplete);
                }
                if (cols.has('updated_at')) updates.push('updated_at = CURRENT_TIMESTAMP');
                params.push(id);
                const res = await db.run(`UPDATE meal_log SET ${updates.join(', ')} WHERE id = ? ${whereNotDeleted}`, params);
                if (!res.changes) {
                    throw httpError(404, 'Meal entry not found');
                }
                return { status: 'updated', id: String(id) };
            });
        },

        async deleteRecord(id) {
            if (mode !== 'readwrite') {
                const err = new Error('Extension is configured as read-only');
                err.statusCode = 403;
                throw err;
            }
            const cols = await tableColumns(db, 'meal_log');
            const res = await withTransaction(db, () =>
                cols.has('deleted_at')
                    ? db.run(`UPDATE meal_log SET deleted_at = CURRENT_TIMESTAMP, updated_at = CURRENT_TIMESTAMP WHERE id = ? AND deleted_at IS NULL`, [id])
                    : db.run(`DELETE FROM meal_log WHERE id = ?`, [id]),
            );
            if (!res.changes) {
                const err = new Error('Meal entry not found');
                err.statusCode = 404;
                throw err;
            }
            return { status: 'deleted', id: String(id) };
        },
    };
}

module.exports = { createNutritionExtension, VALID_MEALS, VALID_SOURCES, VALID_CONFIDENCE };
