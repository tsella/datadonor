'use strict';
const {
    httpError,
    withTransaction,
    tableExists,
    tableColumns,
    isIsoDate,
    numOrNull,
    round,
    safeDiff,
} = require('./dbHelpers');
const { ensureArtifactTable } = require('./artifacts');

const CANONICAL_REGIONS = ['head', 'left_arm', 'right_arm', 'trunk', 'left_leg', 'right_leg'];
const REGION_ALIASES = {
    head: 'head',
    'l arm': 'left_arm',
    'left arm': 'left_arm',
    left_arm: 'left_arm',
    'r arm': 'right_arm',
    'right arm': 'right_arm',
    right_arm: 'right_arm',
    trunk: 'trunk',
    'l leg': 'left_leg',
    'left leg': 'left_leg',
    left_leg: 'left_leg',
    'r leg': 'right_leg',
    'right leg': 'right_leg',
    right_leg: 'right_leg',
};
const REGION_LABELS = {
    head: 'Head',
    left_arm: 'L Arm',
    right_arm: 'R Arm',
    trunk: 'Trunk',
    left_leg: 'L Leg',
    right_leg: 'R Leg',
};
const REGIONAL_NOISE_FLOOR_KG = 0.4;
const SUM_TOLERANCE_KG = 1.0;

function normalizeRegion(raw) {
    if (typeof raw !== 'string') return null;
    return REGION_ALIASES[raw.trim().toLowerCase()] || null;
}

function createDexaExtension({ db, mode, artifactsDir, getCoreDb }) {
    async function init() {
        if (mode !== 'readwrite') return;
        await ensureArtifactTable(db);
        const hasV2 = await tableExists(db, 'dexa_scans');
        const hasV1 = await tableExists(db, 'dexa');
        if (!hasV2 && !hasV1) {
            await db.exec(`
                CREATE TABLE IF NOT EXISTS dexa_scans (
                    id TEXT PRIMARY KEY,
                    scan_date TEXT NOT NULL,
                    scan_time TEXT,
                    report_id TEXT,
                    machine_model TEXT,
                    weight_kg REAL NOT NULL,
                    fat_pct REAL NOT NULL,
                    fat_kg REAL NOT NULL,
                    lean_soft_tissue_kg REAL NOT NULL,
                    bmc_kg REAL NOT NULL,
                    bmd_g_cm2 REAL,
                    bmd_lsc_g_cm2 REAL,
                    t_score REAL,
                    z_score REAL,
                    vat_area_cm2 REAL,
                    vat_mass_g REAL,
                    vat_volume_cm3 REAL,
                    android_fat_kg REAL,
                    gynoid_fat_kg REAL,
                    almi_kg_m2 REAL,
                    ffmi_kg_m2 REAL,
                    source TEXT,
                    note TEXT,
                    artifact_sha256 TEXT,
                    updated_at TEXT DEFAULT CURRENT_TIMESTAMP,
                    deleted_at TEXT,
                    UNIQUE(scan_date, report_id)
                );
                CREATE TABLE IF NOT EXISTS dexa_regions (
                    scan_id TEXT NOT NULL REFERENCES dexa_scans(id) ON DELETE CASCADE,
                    region TEXT NOT NULL CHECK (region IN ('head','left_arm','right_arm','trunk','left_leg','right_leg')),
                    fat_kg REAL NOT NULL,
                    fat_free_mass_kg REAL NOT NULL,
                    lean_soft_tissue_kg REAL,
                    bmc_kg REAL,
                    region_fat_pct REAL,
                    bmd_g_cm2 REAL,
                    PRIMARY KEY (scan_id, region)
                );
            `);
        }
    }

    async function detectFlavor() {
        if (await tableExists(db, 'dexa_scans')) return 'v2';
        if (await tableExists(db, 'dexa')) return 'v1';
        return 'none';
    }

    async function loadAllScansWithRegions() {
        const flavor = await detectFlavor();
        if (flavor === 'none') return [];

        let scanRows = [];
        let regionRows = [];

        if (flavor === 'v2') {
            scanRows = await db.all(
                `SELECT * FROM dexa_scans WHERE deleted_at IS NULL ORDER BY scan_date ASC`,
            );
            regionRows = await db.all(`SELECT * FROM dexa_regions`);
        } else {
            scanRows = await db.all(`SELECT * FROM dexa ORDER BY scan_date ASC`);
            if (await tableExists(db, 'dexa_regions')) {
                regionRows = await db.all(`SELECT * FROM dexa_regions`);
            }
        }

        const regionsByScan = new Map();
        for (const r of regionRows) {
            const key = r.scan_id || r.scan_date;
            const slug = normalizeRegion(r.region);
            if (!slug) continue;
            if (!regionsByScan.has(key)) regionsByScan.set(key, []);
            const ffm = numOrNull(r.fat_free_mass_kg ?? r.lean_kg);
            const fat = numOrNull(r.fat_kg);
            const total = (ffm !== null && fat !== null) ? ffm + fat : null;
            regionsByScan.get(key).push({
                region: slug,
                label: REGION_LABELS[slug],
                fat_kg: round(fat, 2),
                fat_free_mass_kg: round(ffm, 2),
                lean_soft_tissue_kg: round(numOrNull(r.lean_soft_tissue_kg), 2),
                bmc_kg: round(numOrNull(r.bmc_kg), 2),
                region_fat_pct: round(
                    numOrNull(r.region_fat_pct) ?? (total && total > 0 ? (fat / total) * 100 : null),
                    1,
                ),
                bmd_g_cm2: round(numOrNull(r.bmd_g_cm2), 3),
            });
        }

        return scanRows.map((s) => {
            const id = s.id || s.scan_date;
            const lean = numOrNull(s.lean_soft_tissue_kg ?? s.lean_kg);
            const bmc = numOrNull(s.bmc_kg);
            const ffm = (lean !== null && bmc !== null) ? round(lean + bmc, 2) : null;
            const android = numOrNull(s.android_fat_kg);
            const gynoid = numOrNull(s.gynoid_fat_kg);
            const regions = (regionsByScan.get(id) || regionsByScan.get(s.scan_date) || [])
                .sort((a, b) => CANONICAL_REGIONS.indexOf(a.region) - CANONICAL_REGIONS.indexOf(b.region));

            return {
                id,
                scan_date: s.scan_date,
                scan_time: s.scan_time || null,
                report_id: s.report_id || null,
                machine_model: s.machine_model || s.source || null,
                weight_kg: round(numOrNull(s.weight_kg), 2),
                fat_pct: round(numOrNull(s.fat_pct), 1),
                fat_kg: round(numOrNull(s.fat_kg), 2),
                lean_soft_tissue_kg: round(lean, 2),
                bmc_kg: round(bmc, 2),
                fat_free_mass_kg: ffm,
                bmd_g_cm2: round(numOrNull(s.bmd_g_cm2 ?? s.bmd), 3),
                bmd_lsc_g_cm2: round(numOrNull(s.bmd_lsc_g_cm2) ?? 0.014, 3),
                t_score: round(numOrNull(s.t_score), 2),
                z_score: round(numOrNull(s.z_score), 2),
                vat_area_cm2: round(numOrNull(s.vat_area_cm2), 1),
                vat_mass_g: round(numOrNull(s.vat_mass_g), 1),
                vat_volume_cm3: round(numOrNull(s.vat_volume_cm3), 1),
                android_fat_kg: round(android, 2),
                gynoid_fat_kg: round(gynoid, 2),
                ag_ratio: (android !== null && gynoid !== null && gynoid > 0) ? round(android / gynoid, 2) : null,
                almi_kg_m2: round(numOrNull(s.almi_kg_m2), 2),
                ffmi_kg_m2: round(numOrNull(s.ffmi_kg_m2), 2),
                source: s.source || null,
                note: s.note || null,
                artifact_sha256: s.artifact_sha256 || null,
                updated_at: s.updated_at || null,
                regions,
            };
        });
    }

    async function computeBiaCalibration(scans) {
        if (!getCoreDb || !scans.length) return null;
        try {
            const coreDb = await getCoreDb();
            if (!coreDb) return null;
            const anchors = [];
            for (const scan of scans) {
                if (scan.fat_pct === null) continue;
                const row = await coreDb.get(
                    `SELECT AVG(CAST(value AS REAL)) * 100.0 AS bia_pct
                       FROM health_metrics
                      WHERE data_type = 'HKQuantityTypeIdentifierBodyFatPercentage'
                        AND substr(start_date, 1, 10) = ?`,
                    [scan.scan_date],
                );
                if (row && row.bia_pct !== null) {
                    const biaPct = round(row.bia_pct, 2);
                    anchors.push({
                        scan_date: scan.scan_date,
                        dxa_pct: scan.fat_pct,
                        bia_pct: biaPct,
                        offset_pp: round(scan.fat_pct - biaPct, 2),
                    });
                }
            }
            const latestBiaRow = await coreDb.get(
                `SELECT substr(start_date, 1, 10) AS day, CAST(value AS REAL) * 100.0 AS bia_pct, source
                   FROM health_metrics
                  WHERE data_type = 'HKQuantityTypeIdentifierBodyFatPercentage'
                  ORDER BY start_date DESC LIMIT 1`,
            );
            const latestAnchor = anchors.length ? anchors[anchors.length - 1] : null;
            const latestBiaPct = latestBiaRow ? round(latestBiaRow.bia_pct, 2) : null;
            return {
                anchors,
                latest_scale_day: latestBiaRow ? latestBiaRow.day : null,
                latest_scale_source: latestBiaRow ? latestBiaRow.source : null,
                latest_bia_pct: latestBiaPct,
                calibrated_fat_pct: (latestBiaPct !== null && latestAnchor)
                    ? round(latestBiaPct + latestAnchor.offset_pp, 1)
                    : null,
                latest_offset_pp: latestAnchor ? latestAnchor.offset_pp : null,
                is_extrapolated: Boolean(latestBiaRow && latestAnchor && latestBiaRow.day > latestAnchor.scan_date),
            };
        } catch (_) {
            return null;
        }
    }

    return {
        id: 'dexa',
        schemaVersion: '1.0.0',
        displayName: 'DXA Body Composition',
        mode,
        artifactsDir,
        capabilities: ['read', ...(mode === 'readwrite' ? ['write', 'artifacts'] : []), 'bia_calibration', 'silhouette_overlay'],
        uiCards: [
            {
                card_id: 'dexa.body_composition',
                title: 'DXA Body Composition',
                subtitle: 'Regional silhouette, lean/fat deltas & BIA calibration',
                renderer: 'native',
                enhances: ['gaitBiomechanics.silhouette'],
            },
        ],
        init,

        async getCoverage() {
            const scans = await loadAllScansWithRegions();
            if (!scans.length) {
                return { first_date: null, last_date: null, record_count: 0, last_updated_at: null };
            }
            return {
                first_date: scans[0].scan_date,
                last_date: scans[scans.length - 1].scan_date,
                record_count: scans.length,
                last_updated_at: scans[scans.length - 1].updated_at || scans[scans.length - 1].scan_date,
            };
        },

        getSchema() {
            return {
                extension_id: 'dexa',
                schema_version: '1.0.0',
                units: {
                    weight_kg: 'kg',
                    fat_pct: '% (whole number, 0-100)',
                    fat_kg: 'kg',
                    lean_soft_tissue_kg: 'kg (excludes bone mineral)',
                    bmc_kg: 'kg',
                    fat_free_mass_kg: 'kg (lean_soft_tissue_kg + bmc_kg)',
                    bmd_g_cm2: 'g/cm²',
                    vat_area_cm2: 'cm²',
                    vat_mass_g: 'g',
                },
                precision: {
                    regional_noise_floor_kg: REGIONAL_NOISE_FLOOR_KG,
                    sum_validation_tolerance_kg: SUM_TOLERANCE_KG,
                    default_bmd_lsc_g_cm2: 0.014,
                },
                regions_enum: CANONICAL_REGIONS,
                entities: {
                    scans: {
                        type: 'object',
                        required: ['scan_date', 'weight_kg', 'fat_pct', 'fat_kg', 'lean_soft_tissue_kg', 'bmc_kg', 'regions'],
                        properties: {
                            scan_date: { type: 'string', format: 'date' },
                            scan_time: { type: 'string' },
                            report_id: { type: 'string' },
                            machine_model: { type: 'string' },
                            weight_kg: { type: 'number', minimum: 20, maximum: 300 },
                            fat_pct: { type: 'number', minimum: 2, maximum: 75 },
                            fat_kg: { type: 'number', minimum: 0 },
                            lean_soft_tissue_kg: { type: 'number', minimum: 10 },
                            bmc_kg: { type: 'number', minimum: 0.5 },
                            bmd_g_cm2: { type: 'number' },
                            bmd_lsc_g_cm2: { type: 'number' },
                            t_score: { type: 'number' },
                            vat_area_cm2: { type: 'number' },
                            vat_mass_g: { type: 'number' },
                            android_fat_kg: { type: 'number' },
                            gynoid_fat_kg: { type: 'number' },
                            regions: {
                                type: 'array',
                                minItems: 6,
                                maxItems: 6,
                                items: {
                                    type: 'object',
                                    required: ['region', 'fat_kg', 'fat_free_mass_kg'],
                                    properties: {
                                        region: { type: 'string', enum: CANONICAL_REGIONS },
                                        fat_kg: { type: 'number', minimum: 0 },
                                        fat_free_mass_kg: { type: 'number', minimum: 0 },
                                    },
                                },
                            },
                        },
                    },
                },
            };
        },

        async getSummary() {
            const scans = await loadAllScansWithRegions();
            const latest = scans.length ? scans[scans.length - 1] : null;
            const prior = scans.length >= 2 ? scans[scans.length - 2] : null;

            let deltas = null;
            let regionalDeltas = [];
            if (latest && prior) {
                const dWeight = safeDiff(latest.weight_kg, prior.weight_kg, 2);
                const dFat = safeDiff(latest.fat_kg, prior.fat_kg, 2);
                const dLean = safeDiff(latest.lean_soft_tissue_kg, prior.lean_soft_tissue_kg, 2);
                const dBmd = safeDiff(latest.bmd_g_cm2, prior.bmd_g_cm2, 3);
                const lsc = latest.bmd_lsc_g_cm2 || 0.014;
                deltas = {
                    prior_scan_date: prior.scan_date,
                    d_weight_kg: dWeight,
                    d_fat_kg: dFat,
                    d_lean_kg: dLean,
                    d_fat_pct: safeDiff(latest.fat_pct, prior.fat_pct, 1),
                    d_bmd_g_cm2: dBmd,
                    bmd_change_significant: dBmd !== null ? Math.abs(dBmd) >= lsc : null,
                    pct_loss_from_fat: (dWeight !== null && dWeight < -0.1 && dFat !== null)
                        ? round((100.0 * (-dFat)) / (-dWeight), 1)
                        : null,
                };

                const priorRegMap = new Map(prior.regions.map((r) => [r.region, r]));
                regionalDeltas = latest.regions.map((r) => {
                    const pr = priorRegMap.get(r.region);
                    const df = pr ? safeDiff(r.fat_kg, pr.fat_kg, 2) : null;
                    const dl = pr ? safeDiff(r.fat_free_mass_kg, pr.fat_free_mass_kg, 2) : null;
                    return {
                        ...r,
                        d_fat_kg: df,
                        d_fat_free_mass_kg: dl,
                        fat_delta_significant: df !== null ? Math.abs(df) >= REGIONAL_NOISE_FLOOR_KG : false,
                        ffm_delta_significant: dl !== null ? Math.abs(dl) >= REGIONAL_NOISE_FLOOR_KG : false,
                    };
                });
            } else if (latest) {
                regionalDeltas = latest.regions.map((r) => ({
                    ...r,
                    d_fat_kg: null,
                    d_fat_free_mass_kg: null,
                    fat_delta_significant: false,
                    ffm_delta_significant: false,
                }));
            }

            const biaCalibration = await computeBiaCalibration(scans);

            return {
                extension_id: 'dexa',
                scan_count: scans.length,
                regional_noise_floor_kg: REGIONAL_NOISE_FLOOR_KG,
                latest,
                deltas,
                regions: regionalDeltas,
                weight_at_15pct_kg: latest && latest.fat_free_mass_kg
                    ? round(latest.fat_free_mass_kg / 0.85, 2)
                    : null,
                bia_calibration: biaCalibration,
                history: scans.map((s) => ({
                    id: s.id,
                    scan_date: s.scan_date,
                    weight_kg: s.weight_kg,
                    fat_pct: s.fat_pct,
                    fat_kg: s.fat_kg,
                    fat_free_mass_kg: s.fat_free_mass_kg,
                    vat_area_cm2: s.vat_area_cm2,
                })),
            };
        },

        async getRecords(query = {}) {
            let scans = await loadAllScansWithRegions();
            if (isIsoDate(query.from)) scans = scans.filter((s) => s.scan_date >= query.from);
            if (isIsoDate(query.to)) scans = scans.filter((s) => s.scan_date <= query.to);
            return { extension_id: 'dexa', entity: 'scans', count: scans.length, records: scans };
        },

        async ingestRecord(body, { dryRun = false } = {}) {
            if (mode !== 'readwrite') {
                const err = new Error('Extension is configured as read-only');
                err.statusCode = 403;
                throw err;
            }
            if (!body || typeof body !== 'object') {
                const err = new Error('Request body must be a JSON object');
                err.statusCode = 400;
                throw err;
            }
            if (!isIsoDate(body.scan_date)) {
                const err = new Error('scan_date must be an ISO date (YYYY-MM-DD)');
                err.statusCode = 400;
                throw err;
            }
            const weightKg = numOrNull(body.weight_kg);
            const fatPct = numOrNull(body.fat_pct);
            const fatKg = numOrNull(body.fat_kg);
            const leanKg = numOrNull(body.lean_soft_tissue_kg ?? body.lean_kg);
            const bmcKg = numOrNull(body.bmc_kg);

            if ([weightKg, fatPct, fatKg, leanKg, bmcKg].some((v) => v === null)) {
                const err = new Error('Required numeric fields: weight_kg, fat_pct, fat_kg, lean_soft_tissue_kg (or lean_kg), bmc_kg');
                err.statusCode = 400;
                throw err;
            }
            if (fatPct <= 1.0) {
                const err = new Error('fat_pct must be a whole percentage (e.g. 18.1, not 0.181)');
                err.statusCode = 422;
                throw err;
            }

            const rawRegions = Array.isArray(body.regions) ? body.regions : [];
            const normalizedRegions = [];
            const seen = new Set();
            for (const r of rawRegions) {
                if (!r || typeof r !== 'object') {
                    throw httpError(400, 'Each region entry must be a JSON object');
                }
                const slug = normalizeRegion(r.region);
                if (!slug) {
                    const err = new Error(`Invalid region: ${r.region}`);
                    err.statusCode = 400;
                    throw err;
                }
                if (seen.has(slug)) {
                    const err = new Error(`Duplicate region: ${slug}`);
                    err.statusCode = 400;
                    throw err;
                }
                const rFat = numOrNull(r.fat_kg);
                const rFfm = numOrNull(r.fat_free_mass_kg ?? r.lean_kg);
                if (rFat === null || rFfm === null) {
                    const err = new Error(`Region ${slug} requires numeric fat_kg and fat_free_mass_kg`);
                    err.statusCode = 400;
                    throw err;
                }
                seen.add(slug);
                normalizedRegions.push({
                    region: slug,
                    fat_kg: rFat,
                    fat_free_mass_kg: rFfm,
                    lean_soft_tissue_kg: numOrNull(r.lean_soft_tissue_kg),
                    bmc_kg: numOrNull(r.bmc_kg),
                    region_fat_pct: numOrNull(r.region_fat_pct),
                    bmd_g_cm2: numOrNull(r.bmd_g_cm2),
                });
            }

            if (normalizedRegions.length !== 6) {
                const err = new Error(`All 6 canonical regions are required (${CANONICAL_REGIONS.join(', ')}); received ${normalizedRegions.length}`);
                err.statusCode = 422;
                throw err;
            }

            // Enforce ±1.0 kg regional sum invariant
            const sumFat = normalizedRegions.reduce((a, r) => a + r.fat_kg, 0);
            const sumTotal = normalizedRegions.reduce((a, r) => a + r.fat_kg + r.fat_free_mass_kg, 0);
            const fatDiff = Math.abs(sumFat - fatKg);
            const totalDiff = Math.abs(sumTotal - weightKg);
            if (!body.force && (fatDiff > SUM_TOLERANCE_KG || totalDiff > SUM_TOLERANCE_KG)) {
                const err = new Error(
                    `Regional sum invariant failed (tolerance ±${SUM_TOLERANCE_KG} kg): regional fat sum=${round(sumFat, 2)} vs total fat=${fatKg}; regional total=${round(sumTotal, 2)} vs weight=${weightKg}`,
                );
                err.statusCode = 422;
                throw err;
            }

            const validation = {
                valid: true,
                regional_fat_sum_kg: round(sumFat, 2),
                regional_total_sum_kg: round(sumTotal, 2),
                fat_diff_kg: round(fatDiff, 2),
                total_diff_kg: round(totalDiff, 2),
            };
            if (dryRun) {
                return { dry_run: true, validation, regions: normalizedRegions.length };
            }

            await init();
            const flavor = await detectFlavor();
            const scanId = body.id || body.scan_date;

            await withTransaction(db, async () => {
                if (flavor === 'v2') {
                    await db.run(
                        `INSERT INTO dexa_scans
                            (id, scan_date, scan_time, report_id, machine_model, weight_kg, fat_pct, fat_kg,
                             lean_soft_tissue_kg, bmc_kg, bmd_g_cm2, bmd_lsc_g_cm2, t_score, z_score,
                             vat_area_cm2, vat_mass_g, vat_volume_cm3, android_fat_kg, gynoid_fat_kg,
                             almi_kg_m2, ffmi_kg_m2, source, note, artifact_sha256, updated_at, deleted_at)
                         VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,CURRENT_TIMESTAMP,NULL)
                         ON CONFLICT(id) DO UPDATE SET
                            scan_date=excluded.scan_date, scan_time=excluded.scan_time, report_id=excluded.report_id,
                            machine_model=excluded.machine_model, weight_kg=excluded.weight_kg, fat_pct=excluded.fat_pct,
                            fat_kg=excluded.fat_kg, lean_soft_tissue_kg=excluded.lean_soft_tissue_kg, bmc_kg=excluded.bmc_kg,
                            bmd_g_cm2=excluded.bmd_g_cm2, bmd_lsc_g_cm2=excluded.bmd_lsc_g_cm2, t_score=excluded.t_score,
                            z_score=excluded.z_score, vat_area_cm2=excluded.vat_area_cm2, vat_mass_g=excluded.vat_mass_g,
                            vat_volume_cm3=excluded.vat_volume_cm3, android_fat_kg=excluded.android_fat_kg,
                            gynoid_fat_kg=excluded.gynoid_fat_kg, almi_kg_m2=excluded.almi_kg_m2,
                            ffmi_kg_m2=excluded.ffmi_kg_m2, source=excluded.source, note=excluded.note,
                            artifact_sha256=COALESCE(excluded.artifact_sha256, dexa_scans.artifact_sha256),
                            updated_at=CURRENT_TIMESTAMP, deleted_at=NULL`,
                        [
                            scanId, body.scan_date, body.scan_time || null, body.report_id || null,
                            body.machine_model || null, weightKg, fatPct, fatKg, leanKg, bmcKg,
                            numOrNull(body.bmd_g_cm2 ?? body.bmd), numOrNull(body.bmd_lsc_g_cm2),
                            numOrNull(body.t_score), numOrNull(body.z_score),
                            numOrNull(body.vat_area_cm2), numOrNull(body.vat_mass_g), numOrNull(body.vat_volume_cm3),
                            numOrNull(body.android_fat_kg), numOrNull(body.gynoid_fat_kg),
                            numOrNull(body.almi_kg_m2), numOrNull(body.ffmi_kg_m2),
                            body.source || null, body.note || null, body.artifact_sha256 || null,
                        ],
                    );
                    for (const r of normalizedRegions) {
                        await db.run(
                            `INSERT INTO dexa_regions
                                (scan_id, region, fat_kg, fat_free_mass_kg, lean_soft_tissue_kg, bmc_kg, region_fat_pct, bmd_g_cm2)
                             VALUES (?,?,?,?,?,?,?,?)
                             ON CONFLICT(scan_id, region) DO UPDATE SET
                                fat_kg=excluded.fat_kg, fat_free_mass_kg=excluded.fat_free_mass_kg,
                                lean_soft_tissue_kg=excluded.lean_soft_tissue_kg, bmc_kg=excluded.bmc_kg,
                                region_fat_pct=excluded.region_fat_pct, bmd_g_cm2=excluded.bmd_g_cm2`,
                            [scanId, r.region, r.fat_kg, r.fat_free_mass_kg, r.lean_soft_tissue_kg, r.bmc_kg, r.region_fat_pct, r.bmd_g_cm2],
                        );
                    }
                } else {
                    await db.run(
                        `INSERT INTO dexa
                            (scan_date, weight_kg, fat_pct, fat_kg, lean_kg, bmc_kg, bmd, t_score,
                             vat_area_cm2, vat_mass_g, android_fat_kg, gynoid_fat_kg, source, note)
                         VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                         ON CONFLICT(scan_date) DO UPDATE SET
                            weight_kg=excluded.weight_kg, fat_pct=excluded.fat_pct, fat_kg=excluded.fat_kg,
                            lean_kg=excluded.lean_kg, bmc_kg=excluded.bmc_kg, bmd=excluded.bmd,
                            t_score=excluded.t_score, vat_area_cm2=excluded.vat_area_cm2,
                            vat_mass_g=excluded.vat_mass_g, android_fat_kg=excluded.android_fat_kg,
                            gynoid_fat_kg=excluded.gynoid_fat_kg, source=excluded.source, note=excluded.note`,
                        [
                            body.scan_date, weightKg, fatPct, fatKg, leanKg, bmcKg,
                            numOrNull(body.bmd_g_cm2 ?? body.bmd), numOrNull(body.t_score),
                            numOrNull(body.vat_area_cm2), numOrNull(body.vat_mass_g),
                            numOrNull(body.android_fat_kg), numOrNull(body.gynoid_fat_kg),
                            body.source || null, body.note || body.report_id || null,
                        ],
                    );
                    const regCols = await tableColumns(db, 'dexa_regions');
                    for (const r of normalizedRegions) {
                        const regName = regCols.has('scan_id') ? r.region : REGION_LABELS[r.region];
                        await db.run(
                            `INSERT INTO dexa_regions (scan_date, region, lean_kg, fat_kg, bmc_kg)
                             VALUES (?,?,?,?,?)
                             ON CONFLICT(scan_date, region) DO UPDATE SET
                                lean_kg=excluded.lean_kg, fat_kg=excluded.fat_kg, bmc_kg=excluded.bmc_kg`,
                            [body.scan_date, regName, r.fat_free_mass_kg, r.fat_kg, r.bmc_kg],
                        );
                    }
                }
            });

            return { status: 'upserted', id: scanId, validation };
        },

        async patchRecord(id, body) {
            if (mode !== 'readwrite') {
                const err = new Error('Extension is configured as read-only');
                err.statusCode = 403;
                throw err;
            }
            const flavor = await detectFlavor();
            if (flavor === 'v2') {
                const allowed = ['scan_time', 'report_id', 'machine_model', 'bmd_lsc_g_cm2', 'note', 'artifact_sha256'];
                const updates = [];
                const params = [];
                for (const k of allowed) {
                    if (Object.hasOwn(body, k)) {
                        if (k === 'bmd_lsc_g_cm2') {
                            const val = body[k] === null ? null : numOrNull(body[k]);
                            if (body[k] !== null && (val === null || val <= 0)) {
                                throw httpError(400, 'bmd_lsc_g_cm2 must be a positive number or null');
                            }
                            updates.push(`${k} = ?`);
                            params.push(val);
                        } else {
                            updates.push(`${k} = ?`);
                            params.push(body[k]);
                        }
                    }
                }
                if (!updates.length) {
                    throw httpError(400, 'No patchable fields provided');
                }
                params.push(id);
                let res;
                try {
                    res = await withTransaction(db, () =>
                        db.run(
                            `UPDATE dexa_scans SET ${updates.join(', ')}, updated_at = CURRENT_TIMESTAMP WHERE id = ? AND deleted_at IS NULL`,
                            params,
                        ),
                    );
                } catch (err) {
                    if (err && /UNIQUE constraint failed/i.test(err.message || '')) {
                        throw httpError(409, 'A scan with this scan_date and report_id already exists');
                    }
                    throw err;
                }
                if (!res.changes) {
                    throw httpError(404, 'Scan not found');
                }
                return { status: 'updated', id };
            }
            const res = await db.run(`UPDATE dexa SET note = COALESCE(?, note) WHERE scan_date = ?`, [body.note ?? null, id]);
            if (!res.changes) {
                const err = new Error('Scan not found');
                err.statusCode = 404;
                throw err;
            }
            return { status: 'updated', id };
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
                    `UPDATE dexa_scans SET deleted_at = CURRENT_TIMESTAMP, updated_at = CURRENT_TIMESTAMP WHERE id = ? AND deleted_at IS NULL`,
                    [id],
                );
                if (!res.changes) {
                    const err = new Error('Scan not found');
                    err.statusCode = 404;
                    throw err;
                }
                return { status: 'deleted', id };
            }
            const res = await db.run(`DELETE FROM dexa WHERE scan_date = ?`, [id]);
            if (!res.changes) {
                const err = new Error('Scan not found');
                err.statusCode = 404;
                throw err;
            }
            return { status: 'deleted', id };
        },
    };
}

module.exports = {
    createDexaExtension,
    CANONICAL_REGIONS,
    normalizeRegion,
};
