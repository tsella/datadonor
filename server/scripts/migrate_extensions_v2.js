#!/usr/bin/env node
'use strict';
/**
 * Safe, idempotent migration script to upgrade an existing v1 health SQLite DB
 * (e.g. ~/.hermes/cache/tom_health.db) to the standardized v2 extension schemas
 * (`dexa_scans`, `dexa_regions`, `lab_panels`, `lab_results`, `biomarkers`,
 * `meal_log`, `food_library`, `daily_targets`, `extension_artifacts`) while
 * keeping legacy v1 tables intact (or creating compatibility views) and taking
 * an automatic timestamped backup first.
 *
 * Usage:
 *   node server/scripts/migrate_extensions_v2.js /path/to/tom_health.db --dry-run
 *   node server/scripts/migrate_extensions_v2.js /path/to/tom_health.db
 */
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const sqlite3 = require('sqlite3').verbose();
const { open } = require('sqlite');
const { normalizeRegion } = require('../extensions/dexa');
const { inferDirectionality, computeBand } = require('../extensions/bloodTests');
const { ensureArtifactTable } = require('../extensions/artifacts');

async function tableExists(db, name) {
    const r = await db.get(`SELECT 1 FROM sqlite_master WHERE type='table' AND name=?`, [name]);
    return Boolean(r);
}
async function tableCols(db, name) {
    if (!(await tableExists(db, name))) return new Set();
    const rows = await db.all(`PRAGMA table_info(${name})`);
    return new Set(rows.map((r) => r.name));
}

async function migrate(dbPath, { dryRun = false, noBackup = false } = {}) {
    if (!fs.existsSync(dbPath)) {
        throw new Error(`Database not found: ${dbPath}`);
    }

    if (!dryRun && !noBackup) {
        const stamp = new Date().toISOString().replace(/[:.]/g, '-');
        const backupPath = `${dbPath}.bak-${stamp}`;
        fs.copyFileSync(dbPath, backupPath);
        try { fs.chmodSync(backupPath, 0o600); } catch (_) {}
        console.log(`📦 Backup created: ${backupPath}`);
    }

    const db = await open({
        filename: dbPath,
        driver: sqlite3.Database,
        mode: dryRun ? sqlite3.OPEN_READONLY : (sqlite3.OPEN_READWRITE),
    });

    const report = { dryRun, steps: [] };

    const hasDexaV1 = await tableExists(db, 'dexa');
    const hasPanelsV1 = await tableExists(db, 'panels');
    const hasMeals = await tableExists(db, 'meal_log');
    const hasTargets = await tableExists(db, 'daily_targets');

    if (dryRun) {
        if (hasDexaV1) {
            const c = await db.get(`SELECT COUNT(*) AS n FROM dexa`);
            report.steps.push(`Would migrate ${c.n} rows from dexa -> dexa_scans and normalize dexa_regions.lean_kg -> fat_free_mass_kg with canonical region slugs.`);
        }
        if (hasPanelsV1) {
            const p = await db.get(`SELECT COUNT(*) AS n FROM panels WHERE COALESCE(source,'') != 'DXA_FitPal'`);
            const dxaDup = await db.get(`SELECT COUNT(*) AS n FROM panels WHERE source = 'DXA_FitPal'`);
            const emptyP = await db.get(`SELECT COUNT(*) AS n FROM panels p LEFT JOIN results r ON r.panel_id = p.id WHERE COALESCE(p.source,'') != 'DXA_FitPal' GROUP BY p.id HAVING COUNT(r.id)=0`);
            const hsCrp = await db.get(`SELECT COUNT(*) AS n FROM results r JOIN biomarkers b ON b.id=r.biomarker_id WHERE b.code='hs_crp' AND r.value=0.5`);
            report.steps.push(`Would migrate ${p.n} blood panels -> lab_panels/lab_results (skipping ${dxaDup.n} duplicate DXA_FitPal panel, marking stub panels, restoring '<' qualifier on ${hsCrp?.n || 0} hs-CRP 0.5 rows, and flagging vitamin_d unit_verified=0 until confirmed).`);
        }
        if (hasMeals) {
            const cols = await tableCols(db, 'meal_log');
            const missing = ['client_entry_uuid', 'eaten_at', 'food_id', 'quantity', 'kcal_low', 'kcal_high', 'fiber_g', 'saturated_fat_g', 'sodium_mg', 'alcohol_g', 'macros_complete', 'artifact_sha256', 'updated_at', 'deleted_at']
                .filter((c) => !cols.has(c));
            report.steps.push(`Would add ${missing.length} v2 columns to meal_log (${missing.join(', ')}) and create food_library + extension_artifacts.`);
        }
        if (hasTargets) {
            const cols = await tableCols(db, 'daily_targets');
            const missing = ['finalized_in_kcal', 'finalized_out_kcal'].filter((c) => !cols.has(c));
            report.steps.push(`Would add ${missing.length} columns to daily_targets (${missing.join(', ') || 'none needed'}).`);
        }
        await db.close();
        return report;
    }

    await db.exec('PRAGMA foreign_keys = OFF');
    await db.exec('BEGIN IMMEDIATE');
    try {
        await ensureArtifactTable(db);

        // 1. DEXA v1 -> v2
        if (hasDexaV1) {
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
            `);
            const scans = await db.all(`SELECT * FROM dexa`);
            for (const s of scans) {
                const reportId = (s.note && /^[A-Z0-9]{6,}$/.test(s.note.trim())) ? s.note.trim() : null;
                await db.run(
                    `INSERT INTO dexa_scans
                        (id, scan_date, report_id, machine_model, weight_kg, fat_pct, fat_kg,
                         lean_soft_tissue_kg, bmc_kg, bmd_g_cm2, bmd_lsc_g_cm2, t_score,
                         vat_area_cm2, vat_mass_g, android_fat_kg, gynoid_fat_kg, source, note)
                     VALUES (?,?,?,?,?,?,?,?,?,?,0.014,?,?,?,?,?,?,?)
                     ON CONFLICT(id) DO NOTHING`,
                    [s.scan_date, s.scan_date, reportId, s.source, s.weight_kg, s.fat_pct, s.fat_kg, s.lean_kg, s.bmc_kg, s.bmd, s.t_score, s.vat_area_cm2, s.vat_mass_g, s.android_fat_kg, s.gynoid_fat_kg, s.source, s.note],
                );
            }
            const regCols = await tableCols(db, 'dexa_regions');
            if (regCols.size && !regCols.has('fat_free_mass_kg')) {
                const oldRegs = await db.all(`SELECT * FROM dexa_regions`);
                await db.exec(`ALTER TABLE dexa_regions RENAME TO dexa_regions_v1_backup`);
                await db.exec(`
                    CREATE TABLE dexa_regions (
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
                for (const r of oldRegs) {
                    const slug = normalizeRegion(r.region);
                    if (!slug) continue;
                    const tot = (Number(r.fat_kg) || 0) + (Number(r.lean_kg) || 0);
                    const pct = tot > 0 ? Math.round((Number(r.fat_kg) / tot) * 1000) / 10 : null;
                    await db.run(
                        `INSERT INTO dexa_regions (scan_id, region, fat_kg, fat_free_mass_kg, bmc_kg, region_fat_pct)
                         VALUES (?,?,?,?,?,?) ON CONFLICT(scan_id, region) DO NOTHING`,
                        [r.scan_date, slug, r.fat_kg, r.lean_kg, r.bmc_kg, pct],
                    );
                }
            }
            report.steps.push(`Migrated ${scans.length} DEXA scans + normalized dexa_regions.`);
        }

        // 2. Blood tests v1 -> v2
        if (hasPanelsV1) {
            await db.exec(`
                CREATE TABLE IF NOT EXISTS lab_panels (
                    id TEXT PRIMARY KEY,
                    panel_date TEXT NOT NULL,
                    draw_time TEXT,
                    fasting_hours REAL,
                    source TEXT NOT NULL,
                    external_report_id TEXT DEFAULT '',
                    panel_status TEXT NOT NULL DEFAULT 'complete' CHECK (panel_status IN ('complete','partial','stub')),
                    notes TEXT,
                    artifact_sha256 TEXT,
                    created_at TEXT DEFAULT CURRENT_TIMESTAMP,
                    updated_at TEXT DEFAULT CURRENT_TIMESTAMP,
                    deleted_at TEXT,
                    UNIQUE(panel_date, source, external_report_id)
                );
                CREATE TABLE IF NOT EXISTS lab_results (
                    id TEXT PRIMARY KEY,
                    panel_id TEXT NOT NULL REFERENCES lab_panels(id) ON DELETE CASCADE,
                    biomarker_code TEXT NOT NULL,
                    value REAL NOT NULL,
                    qualifier TEXT NOT NULL DEFAULT '=' CHECK (qualifier IN ('=','<','<=','>','>=')),
                    raw_value_text TEXT,
                    raw_unit TEXT,
                    unit_verified INTEGER NOT NULL DEFAULT 1,
                    lab_ref_low REAL,
                    lab_ref_high REAL,
                    assay_method TEXT,
                    raw_status TEXT,
                    computed_band TEXT NOT NULL DEFAULT 'in_range',
                    updated_at TEXT DEFAULT CURRENT_TIMESTAMP,
                    UNIQUE(panel_id, biomarker_code)
                );
            `);
            const bioCols = await tableCols(db, 'biomarkers');
            if (!bioCols.has('directionality')) {
                await db.exec(`ALTER TABLE biomarkers ADD COLUMN directionality TEXT DEFAULT 'mid_band'`);
            }
            if (!bioCols.has('canonical_unit')) {
                await db.exec(`ALTER TABLE biomarkers ADD COLUMN canonical_unit TEXT`);
                await db.exec(`UPDATE biomarkers SET canonical_unit = unit WHERE canonical_unit IS NULL`);
            }
            if (!bioCols.has('optimal_source')) {
                await db.exec(`ALTER TABLE biomarkers ADD COLUMN optimal_source TEXT`);
            }
            const markers = await db.all(`SELECT * FROM biomarkers`);
            for (const m of markers) {
                const dir = inferDirectionality(m.code, null);
                await db.run(`UPDATE biomarkers SET directionality = ? WHERE id = ?`, [dir, m.id]);
            }

            const panels = await db.all(
                `SELECT p.*, COUNT(r.id) AS res_count FROM panels p LEFT JOIN results r ON r.panel_id = p.id
                  WHERE COALESCE(p.source, '') != 'DXA_FitPal' GROUP BY p.id`,
            );
            let migratedPanels = 0;
            let migratedResults = 0;
            for (const p of panels) {
                const pid = `v1-panel-${p.id}`;
                const status = Number(p.res_count) === 0 ? 'stub' : 'complete';
                await db.run(
                    `INSERT INTO lab_panels (id, panel_date, source, external_report_id, panel_status, notes, created_at)
                     VALUES (?,?,?,?,?,?,?) ON CONFLICT(panel_date, source, external_report_id) DO NOTHING`,
                    [pid, p.panel_date, p.source || 'Unknown', '', status, p.notes, p.created_at],
                );
                migratedPanels += 1;
                const rows = await db.all(
                    `SELECT r.*, b.code, b.unit, b.ref_low, b.ref_high, b.optimal_low, b.optimal_high, b.directionality
                       FROM results r JOIN biomarkers b ON b.id = r.biomarker_id WHERE r.panel_id = ?`,
                    [p.id],
                );
                for (const r of rows) {
                    const dir = inferDirectionality(r.code, r.directionality);
                    const isCensored = r.code === 'hs_crp' && Number(r.value) === 0.5;
                    const qualifier = isCensored ? '<' : '=';
                    const unitVerified = r.code === 'vitamin_d' ? 0 : 1;
                    const band = computeBand({
                        value: Number(r.value),
                        qualifier,
                        directionality: dir,
                        labRefLow: r.ref_low,
                        labRefHigh: r.ref_high,
                        optLow: r.optimal_low,
                        optHigh: r.optimal_high,
                    });
                    await db.run(
                        `INSERT INTO lab_results
                            (id, panel_id, biomarker_code, value, qualifier, raw_value_text, raw_unit,
                             unit_verified, lab_ref_low, lab_ref_high, raw_status, computed_band)
                         VALUES (?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(panel_id, biomarker_code) DO NOTHING`,
                        [
                            `v1-res-${r.id}`, pid, r.code, r.value, qualifier,
                            isCensored ? '<0.5' : String(r.value), r.unit, unitVerified,
                            r.ref_low, r.ref_high, r.status, band,
                        ],
                    );
                    migratedResults += 1;
                }
            }
            report.steps.push(`Migrated ${migratedPanels} blood panels and ${migratedResults} results (excluded DXA_FitPal, flagged vitamin_d unit_verified=0, restored hs_crp '<0.5' qualifier).`);
        }

        // 3. Nutrition v1 -> v2 (non-destructive ALTER TABLE)
        if (hasMeals) {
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
            `);
            const cols = await tableCols(db, 'meal_log');
            const additions = [
                ['client_entry_uuid', 'TEXT'],
                ['eaten_at', 'TEXT'],
                ['food_id', 'TEXT'],
                ['quantity', 'REAL DEFAULT 1.0'],
                ['kcal_low', 'REAL'],
                ['kcal_high', 'REAL'],
                ['fiber_g', 'REAL'],
                ['saturated_fat_g', 'REAL'],
                ['sodium_mg', 'REAL'],
                ['alcohol_g', 'REAL'],
                ['macros_complete', 'INTEGER DEFAULT 1'],
                ['artifact_sha256', 'TEXT'],
                ['updated_at', 'TEXT'],
                ['deleted_at', 'TEXT'],
            ];
            for (const [col, def] of additions) {
                if (!cols.has(col)) {
                    await db.exec(`ALTER TABLE meal_log ADD COLUMN ${col} ${def}`);
                }
            }
            await db.exec(`CREATE UNIQUE INDEX IF NOT EXISTS idx_meal_log_client_uuid ON meal_log(client_entry_uuid)`);
            await db.exec(`UPDATE meal_log SET confidence = 'low' WHERE confidence IS NULL OR TRIM(confidence) = ''`);
            await db.exec(`UPDATE meal_log SET macros_complete = 0 WHERE kcal > 50 AND COALESCE(protein_g,0)=0 AND COALESCE(carbs_g,0)=0 AND COALESCE(fat_g,0)=0`);
            const noUuidRows = await db.all(`SELECT id FROM meal_log WHERE client_entry_uuid IS NULL`);
            for (const r of noUuidRows) {
                await db.run(`UPDATE meal_log SET client_entry_uuid = ? WHERE id = ?`, [`v1-meal-${r.id}-${crypto.randomBytes(4).toString('hex')}`, r.id]);
            }
            report.steps.push(`Upgraded meal_log with v2 columns, backfilled ${noUuidRows.length} client_entry_uuid keys, and flagged incomplete-macro rows.`);
        }

        if (hasTargets) {
            const cols = await tableCols(db, 'daily_targets');
            if (!cols.has('finalized_in_kcal')) {
                await db.exec(`ALTER TABLE daily_targets ADD COLUMN finalized_in_kcal REAL`);
                await db.exec(`UPDATE daily_targets SET finalized_in_kcal = actual_in_kcal WHERE finalized = 1`);
            }
            if (!cols.has('finalized_out_kcal')) {
                await db.exec(`ALTER TABLE daily_targets ADD COLUMN finalized_out_kcal REAL`);
                await db.exec(`UPDATE daily_targets SET finalized_out_kcal = actual_out_kcal WHERE finalized = 1`);
            }
            report.steps.push(`Upgraded daily_targets with finalized_in_kcal / finalized_out_kcal.`);
        }

        await db.exec('COMMIT');
        await db.exec('PRAGMA foreign_keys = ON');
    } catch (err) {
        await db.exec('ROLLBACK');
        await db.close();
        throw err;
    }

    await db.close();
    return report;
}

if (require.main === module) {
    const args = process.argv.slice(2);
    const dbArg = args.find((a) => !a.startsWith('--'));
    if (!dbArg) {
        console.error('Usage: node migrate_extensions_v2.js <path-to-sqlite-db> [--dry-run] [--no-backup]');
        process.exit(1);
    }
    const dryRun = args.includes('--dry-run');
    const noBackup = args.includes('--no-backup');
    migrate(path.resolve(dbArg), { dryRun, noBackup })
        .then((res) => {
            console.log(dryRun ? '=== DRY RUN ===' : '=== MIGRATION COMPLETE ===');
            for (const step of res.steps) console.log(`• ${step}`);
        })
        .catch((err) => {
            console.error(`❌ Migration failed: ${err.message}`);
            process.exit(1);
        });
}

module.exports = { migrate };
