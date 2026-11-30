'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const path = require('path');
const fs = require('fs');
const sqlite3 = require('sqlite3').verbose();
const { open } = require('sqlite');
const { startServer, tempDir } = require('./helpers');
const { migrate } = require('../scripts/migrate_extensions_v2');

function jsonOpts(body, method = 'POST') {
  return {
    method,
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  };
}

test('extensions catalog is empty by default when none are configured', async () => {
  const srv = await startServer();
  try {
    const res = await srv.call('/api/v1/extensions');
    assert.equal(res.status, 200);
    assert.equal(res.json.protocol_version, '1.0');
    assert.deepEqual(res.json.extensions, []);
    const missing = await srv.call('/api/v1/extensions/dexa/schema');
    assert.equal(missing.status, 404);
  } finally {
    await srv.stop();
  }
});

test('full lifecycle: discovery, schema, DEXA + BIA calibration, Blood Tests, Nutrition & Artifacts', async () => {
  const extDir = tempDir();
  const sharedDb = path.join(extDir, 'custom_health_archive.sqlite');
  const srv = await startServer({
    extensions: {
      dexa: { enabled: true, database: sharedDb, mode: 'readwrite', artifacts_dir: path.join(extDir, 'art-dexa') },
      'blood-tests': { enabled: true, database: sharedDb, mode: 'readwrite', artifacts_dir: path.join(extDir, 'art-blood') },
      nutrition: { enabled: true, database: sharedDb, mode: 'readwrite', artifacts_dir: path.join(extDir, 'art-nutr') },
    },
  });

  try {
    // 1. Discovery & self-describing schemas
    const cat = await srv.call('/api/v1/extensions');
    assert.equal(cat.status, 200);
    assert.deepEqual(cat.json.extensions.map((e) => e.id).sort(), ['blood-tests', 'dexa', 'nutrition']);

    for (const extId of ['dexa', 'blood-tests', 'nutrition']) {
      const sch = await srv.call(`/api/v1/extensions/${extId}/schema`);
      assert.equal(sch.status, 200);
      assert.equal(sch.json.extension_id, extId);
    }

    // 2. DEXA validation guards: reject fractional fat_pct & bad regional sum
    const badPct = await srv.call('/api/v1/extensions/dexa/records', jsonOpts({
      scan_date: '2026-08-06',
      weight_kg: 92.9, fat_pct: 0.209, fat_kg: 19.44, lean_soft_tissue_kg: 70.21, bmc_kg: 3.25,
      regions: [],
    }));
    assert.equal(badPct.status, 422);

    const badSum = await srv.call('/api/v1/extensions/dexa/records', jsonOpts({
      scan_date: '2026-08-06',
      weight_kg: 92.9, fat_pct: 20.9, fat_kg: 19.44, lean_soft_tissue_kg: 70.21, bmc_kg: 3.25,
      regions: [
        { region: 'head', fat_kg: 1.0, fat_free_mass_kg: 4.75 },
        { region: 'left_arm', fat_kg: 1.0, fat_free_mass_kg: 4.58 },
        { region: 'right_arm', fat_kg: 1.0, fat_free_mass_kg: 4.83 },
        { region: 'trunk', fat_kg: 5.0, fat_free_mass_kg: 35.58 },
        { region: 'left_leg', fat_kg: 1.0, fat_free_mass_kg: 12.31 },
        { region: 'right_leg', fat_kg: 1.0, fat_free_mass_kg: 11.43 },
      ],
    }));
    assert.equal(badSum.status, 422);

    // Dry-run valid scan 1
    const scan1 = {
      scan_date: '2026-08-06', report_id: 'A0806260E', machine_model: 'FitPal Horizon Wi',
      weight_kg: 92.9, fat_pct: 20.9, fat_kg: 19.44, lean_soft_tissue_kg: 70.21, bmc_kg: 3.25,
      bmd_g_cm2: 1.32, bmd_lsc_g_cm2: 0.014, t_score: 1.8, vat_area_cm2: 95.0,
      regions: [
        { region: 'head', fat_kg: 1.12, fat_free_mass_kg: 4.75 },
        { region: 'left_arm', fat_kg: 1.15, fat_free_mass_kg: 4.58 },
        { region: 'right_arm', fat_kg: 1.21, fat_free_mass_kg: 4.83 },
        { region: 'trunk', fat_kg: 10.22, fat_free_mass_kg: 35.58 },
        { region: 'left_leg', fat_kg: 2.86, fat_free_mass_kg: 12.31 },
        { region: 'right_leg', fat_kg: 2.88, fat_free_mass_kg: 11.43 },
      ],
    };
    const dryRes = await srv.call('/api/v1/extensions/dexa/records?dry_run=true', jsonOpts(scan1));
    assert.equal(dryRes.status, 200);
    assert.equal(dryRes.json.dry_run, true);
    assert.equal(dryRes.json.validation.valid, true);

    assert.equal((await srv.call('/api/v1/extensions/dexa/records', jsonOpts(scan1))).status, 201);
    const scan2 = {
      scan_date: '2026-11-12', report_id: 'A11122605', machine_model: 'FitPal Horizon Wi',
      weight_kg: 88.61, fat_pct: 18.1, fat_kg: 16.08, lean_soft_tissue_kg: 69.28, bmc_kg: 3.25,
      bmd_g_cm2: 1.288, bmd_lsc_g_cm2: 0.014, t_score: 1.4, vat_area_cm2: 74.0,
      regions: [
        { region: 'head', fat_kg: 1.10, fat_free_mass_kg: 4.66 },
        { region: 'left_arm', fat_kg: 1.06, fat_free_mass_kg: 4.39 },
        { region: 'right_arm', fat_kg: 0.90, fat_free_mass_kg: 5.18 },
        { region: 'trunk', fat_kg: 7.97, fat_free_mass_kg: 34.63 },
        { region: 'left_leg', fat_kg: 2.62, fat_free_mass_kg: 11.91 },
        { region: 'right_leg', fat_kg: 2.42, fat_free_mass_kg: 11.75 },
      ],
    };
    assert.equal((await srv.call('/api/v1/extensions/dexa/records', jsonOpts(scan2))).status, 201);

    // Seed HealthKit BIA readings into datadonor.sqlite to test live BIA calibration
    assert.equal((await srv.call('/api/v1/health-sync/post', jsonOpts({
      device_id: 'dev-1',
      data: [
        { uuid: 'bia-1', type: 'HKQuantityTypeIdentifierBodyFatPercentage', start_date: '2026-08-06T07:00:00Z', end_date: '2026-08-06T07:00:00Z', value: '0.218', unit: '%', source: 'Withings' },
        { uuid: 'bia-2', type: 'HKQuantityTypeIdentifierBodyFatPercentage', start_date: '2026-11-12T07:00:00Z', end_date: '2026-11-12T07:00:00Z', value: '0.2152', unit: '%', source: 'Withings' },
        { uuid: 'bia-3', type: 'HKQuantityTypeIdentifierBodyFatPercentage', start_date: '2026-11-28T07:00:00Z', end_date: '2026-11-28T07:00:00Z', value: '0.211', unit: '%', source: 'Withings' },
      ],
      anchors: {},
      deleted_uuids: [],
    }))).status, 201);

    const dexaSum = await srv.call('/api/v1/extensions/dexa/summary');
    assert.equal(dexaSum.status, 200);
    assert.equal(dexaSum.json.scan_count, 2);
    assert.equal(dexaSum.json.deltas.pct_loss_from_fat, 78.3);
    assert.equal(dexaSum.json.deltas.bmd_change_significant, true);
    const trunk = dexaSum.json.regions.find((r) => r.region === 'trunk');
    const lArm = dexaSum.json.regions.find((r) => r.region === 'left_arm');
    assert.equal(trunk.fat_delta_significant, true);
    assert.equal(lArm.fat_delta_significant, false);
    assert.equal(dexaSum.json.bia_calibration.anchors.length, 2);
    assert.equal(dexaSum.json.bia_calibration.latest_offset_pp, -3.42);
    assert.equal(dexaSum.json.bia_calibration.calibrated_fat_pct, 17.7);

    // 3. Blood tests: register biomarkers, reject unknown marker, test censored '<0.5' & directional range
    assert.equal((await srv.call('/api/v1/extensions/blood-tests/records', jsonOpts({
      entity: 'biomarkers',
      biomarkers: [
        { code: 'apob', name: 'ApoB', category: 'lipids', canonical_unit: 'mg/dL', directionality: 'lower_better', optimal_high: 60 },
        { code: 'hs_crp', name: 'hs-CRP', category: 'inflammation', canonical_unit: 'mg/L', directionality: 'lower_better', optimal_high: 0.5 },
        { code: 'remnant_cholesterol', name: 'Remnant Cholesterol', category: 'lipids', canonical_unit: 'mg/dL', directionality: 'lower_better', optimal_high: 18 },
        { code: 'vitamin_d', name: 'Vitamin D', category: 'nutrients', canonical_unit: 'ng/mL', directionality: 'mid_band', optimal_low: 40, optimal_high: 60 },
      ],
    }))).status, 201);

    const unknownRes = await srv.call('/api/v1/extensions/blood-tests/records', jsonOpts({
      panel_date: '2026-11-03', source: 'Rythm',
      results: [{ biomarker_code: 'does_not_exist', value: 10 }],
    }));
    assert.equal(unknownRes.status, 422);

    const panelRes = await srv.call('/api/v1/extensions/blood-tests/records', jsonOpts({
      panel_date: '2026-11-03', source: 'Rythm',
      results: [
        { biomarker_code: 'apob', value: 49.9, lab_ref_high: 90, raw_status: 'average' },
        { biomarker_code: 'hs_crp', value: '<0.5', lab_ref_high: 3.0, raw_status: 'optimal' },
        { biomarker_code: 'remnant_cholesterol', value: 7.8, lab_ref_low: 20.0, lab_ref_high: 24.0, raw_status: 'optimal' },
        { biomarker_code: 'vitamin_d', value: 59.7, unit_verified: false, lab_ref_low: 30, lab_ref_high: 100 },
      ],
    }));
    assert.equal(panelRes.status, 201);

    const bloodSum = await srv.call('/api/v1/extensions/blood-tests/summary?codes=apob,hs_crp,remnant_cholesterol,vitamin_d');
    assert.equal(bloodSum.status, 200);
    const byCode = Object.fromEntries(bloodSum.json.tracked_markers.map((m) => [m.code, m]));
    assert.equal(byCode.apob.computed_band, 'optimal');
    assert.equal(byCode.hs_crp.qualifier, '<');
    assert.equal(byCode.hs_crp.computed_band, 'censored');
    assert.equal(byCode.remnant_cholesterol.computed_band, 'optimal'); // Not false-low!
    assert.equal(byCode.vitamin_d.unit_verified, false);

    // 4. Nutrition: target + idempotent meal + patch + summary + soft delete
    assert.equal((await srv.call('/api/v1/extensions/nutrition/records', jsonOpts({
      entity: 'daily_targets',
      day: '2026-11-28', target_kcal: 2000, protein_g: 185, carbs_g: 170, fat_g: 65, tdee: 2500, addback_kcal: 150, reco_label: 'PROCEED',
    }))).status, 201);

    const meal1 = await srv.call('/api/v1/extensions/nutrition/records', jsonOpts({
      client_entry_uuid: 'meal-uuid-1',
      day: '2026-11-28', meal: 'lunch', description: 'Chicken breast 250g',
      kcal: 410, protein_g: 77, carbs_g: 0, fat_g: 9, source: 'text', confidence: 'high',
    }));
    assert.equal(meal1.status, 201);
    // Idempotent retry with same client_entry_uuid
    assert.equal((await srv.call('/api/v1/extensions/nutrition/records', jsonOpts({
      client_entry_uuid: 'meal-uuid-1',
      day: '2026-11-28', meal: 'lunch', description: 'Chicken breast 250g',
      kcal: 410, protein_g: 77, carbs_g: 0, fat_g: 9, source: 'text', confidence: 'high',
    }))).status, 201);

    assert.equal((await srv.call(`/api/v1/extensions/nutrition/records/${meal1.json.id}`, jsonOpts({ kcal: 450, protein_g: 82 }, 'PATCH'))).status, 200);

    const nutSum = await srv.call('/api/v1/extensions/nutrition/summary?day=2026-11-28');
    assert.equal(nutSum.status, 200);
    assert.equal(nutSum.json.today.kcal, 450);
    assert.equal(nutSum.json.today.meal_count, 1);
    assert.equal(nutSum.json.remaining.kcal, 1550);

    assert.equal((await srv.call(`/api/v1/extensions/nutrition/records/${meal1.json.id}`, { method: 'DELETE' })).status, 200);
    const nutAfter = await srv.call('/api/v1/extensions/nutrition/summary?day=2026-11-28');
    assert.equal(nutAfter.json.today.meal_count, 0);

    // 5. Artifact upload & retrieval
    const samplePdf = Buffer.from('%PDF-1.4 fake dexa report bytes').toString('base64');
    const up = await srv.call('/api/v1/extensions/dexa/artifacts', jsonOpts({
      entity_type: 'scan', entity_ref: '2026-11-12', filename: '20261112_dexa.pdf',
      mime_type: 'application/pdf', data_base64: samplePdf,
    }));
    assert.equal(up.status, 201);
    assert.match(up.json.sha256, /^[a-f0-9]{64}$/);
    const dl = await srv.call(`/api/v1/extensions/dexa/artifacts/${up.json.sha256}`);
    assert.equal(dl.status, 200);
    assert.equal(dl.raw, '%PDF-1.4 fake dexa report bytes');
  } finally {
    await srv.stop();
  }
});

test('migrate_extensions_v2 upgrades v1 tom_health.db safely and idempotently', async () => {
  const dir = tempDir();
  const dbPath = path.join(dir, 'tom_health.db');
  const db = await open({ filename: dbPath, driver: sqlite3.Database });
  await db.exec(`
    CREATE TABLE dexa (scan_date TEXT PRIMARY KEY, weight_kg REAL, fat_pct REAL, fat_kg REAL, lean_kg REAL, bmc_kg REAL, bmd REAL, t_score REAL, vat_area_cm2 REAL, vat_mass_g REAL, android_fat_kg REAL, gynoid_fat_kg REAL, source TEXT, note TEXT);
    CREATE TABLE dexa_regions (scan_date TEXT, region TEXT, lean_kg REAL, fat_kg REAL, bmc_kg REAL, PRIMARY KEY (scan_date, region));
    INSERT INTO dexa VALUES ('2026-11-12', 88.61, 18.1, 16.08, 69.28, 3.25, 1.288, 1.4, 74.0, 350, 1.5, 2.5, 'FitPal Horizon Wi', 'A11122605');
    INSERT INTO dexa_regions VALUES ('2026-11-12', 'Trunk', 34.63, 7.97, NULL);

    CREATE TABLE panels (id INTEGER PRIMARY KEY, panel_date TEXT NOT NULL UNIQUE, source TEXT, notes TEXT, created_at TEXT DEFAULT CURRENT_TIMESTAMP);
    CREATE TABLE biomarkers (id INTEGER PRIMARY KEY, code TEXT NOT NULL UNIQUE, name TEXT NOT NULL, unit TEXT, ref_low REAL, ref_high REAL, category TEXT, optimal_low REAL, optimal_high REAL);
    CREATE TABLE results (id INTEGER PRIMARY KEY, panel_id INTEGER NOT NULL, biomarker_id INTEGER NOT NULL, value REAL, status TEXT, UNIQUE(panel_id, biomarker_id));
    INSERT INTO panels (id, panel_date, source) VALUES (1, '2026-11-03', 'Rythm'), (2, '2026-08-06', 'DXA_FitPal'), (3, '2022-01-09', 'BioReference');
    INSERT INTO biomarkers (id, code, name, unit, ref_low, ref_high, category, optimal_low, optimal_high)
      VALUES (1, 'hs_crp', 'hs-CRP', 'mg/L', 0, 3.0, 'inflammation', 0, 0.5),
             (2, 'vitamin_d', 'Vitamin D', 'ng/mL', 30, 100, 'nutrients', 40, 60);
    INSERT INTO results (id, panel_id, biomarker_id, value, status) VALUES (1, 1, 1, 0.5, 'optimal'), (2, 1, 2, 59.7, 'optimal');

    CREATE TABLE meal_log (id INTEGER PRIMARY KEY AUTOINCREMENT, day DATE NOT NULL, logged_at TEXT NOT NULL, meal TEXT, description TEXT NOT NULL, kcal REAL NOT NULL, protein_g REAL DEFAULT 0, carbs_g REAL DEFAULT 0, fat_g REAL DEFAULT 0, source TEXT DEFAULT 'photo', confidence TEXT, image_path TEXT, notes TEXT);
    INSERT INTO meal_log (day, logged_at, meal, description, kcal, protein_g, carbs_g, fat_g, source, confidence)
      VALUES ('2026-11-28', '2026-11-28T12:00:00', 'lunch', 'mystery calories', 300, 0, 0, 0, 'text', '');
  `);
  await db.close();

  const dry = await migrate(dbPath, { dryRun: true });
  assert.equal(dry.dryRun, true);
  assert.ok(dry.steps.length >= 3);

  const res = await migrate(dbPath);
  assert.equal(res.dryRun, false);
  assert.ok(fs.readdirSync(dir).some((f) => f.startsWith('tom_health.db.bak-')));

  const migrated = await open({ filename: dbPath, driver: sqlite3.Database });
  const reg = await migrated.get(`SELECT * FROM dexa_regions WHERE scan_id = '2026-11-12'`);
  assert.equal(reg.region, 'trunk');
  assert.equal(reg.fat_free_mass_kg, 34.63);

  const panels = await migrated.all(`SELECT * FROM lab_panels ORDER BY panel_date DESC`);
  assert.equal(panels.length, 2); // DXA_FitPal excluded!
  assert.equal(panels.find((p) => p.panel_date === '2022-01-09').panel_status, 'stub');

  const hscrp = await migrated.get(`SELECT * FROM lab_results WHERE biomarker_code = 'hs_crp'`);
  assert.equal(hscrp.qualifier, '<');
  assert.equal(hscrp.computed_band, 'censored');

  const vitd = await migrated.get(`SELECT * FROM lab_results WHERE biomarker_code = 'vitamin_d'`);
  assert.equal(vitd.unit_verified, 0);

  const meal = await migrated.get(`SELECT * FROM meal_log WHERE id = 1`);
  assert.equal(meal.macros_complete, 0);
  assert.equal(meal.confidence, 'low');
  assert.ok(meal.client_entry_uuid);
  await migrated.close();
});

test('audit hardening: concurrent shared-DB writes, cross-extension artifacts, strict ISO dates, PATCH validation & band recomputation', async () => {
  const dir = tempDir();
  const extDb = path.join(dir, 'shared_ext.sqlite');
  const srv = await startServer({
    extensions: {
      dexa: { enabled: true, mode: 'readwrite', database: extDb },
      'blood-tests': { enabled: true, mode: 'readwrite', database: extDb },
      nutrition: { enabled: true, mode: 'readwrite', database: extDb },
    },
  });
  try {
    // 1. Register biomarker & run concurrent writes across extensions sharing one SQLite file
    const regRes = await srv.call('/api/v1/extensions/blood-tests/records', jsonOpts({
      entity: 'biomarkers',
      biomarkers: [{ code: 'apob', name: 'ApoB', category: 'lipids', canonical_unit: 'mg/dL', directionality: 'lower_better', optimal_low: 0, optimal_high: 70 }],
    }));
    assert.equal(regRes.status, 201);

    const concurrent = await Promise.all([
      srv.call('/api/v1/extensions/blood-tests/records', jsonOpts({
        panel_date: '2026-11-20',
        source: 'Quest',
        results: [{ biomarker_code: 'apob', value: '120', lab_ref_low: 0, lab_ref_high: 90 }],
      })),
      srv.call('/api/v1/extensions/nutrition/records', jsonOpts({
        day: '2026-11-20', meal: 'lunch', description: 'Salmon bowl', kcal: 620, protein_g: 46, carbs_g: 52, fat_g: 22,
      })),
      srv.call('/api/v1/extensions/nutrition/records', jsonOpts({
        day: '2026-11-20', meal: 'dinner', description: 'Steak salad', kcal: 710, protein_g: 55, carbs_g: 18, fat_g: 44,
      })),
    ]);
    for (const r of concurrent) {
      assert.equal(r.status, 201, `Concurrent shared-DB write failed: ${JSON.stringify(r.json)}`);
    }

    // 2. Impossible calendar date rejected with 400
    const badDate = await srv.call('/api/v1/extensions/nutrition/records', jsonOpts({
      day: '2026-02-31', meal: 'lunch', description: 'Ghost meal', kcal: 300,
    }));
    assert.equal(badDate.status, 400);

    // 3. Nutrition PATCH rejects invalid meal/kcal with 4xx (not 500)
    const mealId = concurrent[1].json.id;
    const badPatchMeal = await srv.call(`/api/v1/extensions/nutrition/records/${mealId}`, jsonOpts({
      meal: 'midnight_feast',
    }, 'PATCH'));
    assert.equal(badPatchMeal.status, 422);

    const badPatchKcal = await srv.call(`/api/v1/extensions/nutrition/records/${mealId}`, jsonOpts({
      kcal: -50,
    }, 'PATCH'));
    assert.equal(badPatchKcal.status, 400);

    // 4. Blood test PATCH recomputes computed_band when value changes from out_of_range (120) -> optimal (62)
    const bloodRecords = await srv.call('/api/v1/extensions/blood-tests/records');
    assert.equal(bloodRecords.status, 200);
    const resultId = bloodRecords.json.records[0].id;
    assert.equal(bloodRecords.json.records[0].computed_band, 'out_of_range');

    const patchBlood = await srv.call(`/api/v1/extensions/blood-tests/records/${resultId}`, jsonOpts({
      value: '62',
    }, 'PATCH'));
    assert.equal(patchBlood.status, 200);

    const bloodAfter = await srv.call('/api/v1/extensions/blood-tests/summary?codes=apob');
    assert.equal(bloodAfter.status, 200);
    assert.equal(bloodAfter.json.tracked_markers[0].computed_band, 'optimal');

    // 5. Cross-extension SHA-256 artifact isolation on shared SQLite DB
    const sharedBytes = Buffer.from('%PDF-1.4 identical-bytes').toString('base64');
    const artA = await srv.call('/api/v1/extensions/dexa/artifacts', jsonOpts({
      entity_type: 'scan', entity_ref: 's1', filename: 'dexa.pdf', mime_type: 'application/pdf', data_base64: sharedBytes,
    }));
    const artB = await srv.call('/api/v1/extensions/blood-tests/artifacts', jsonOpts({
      entity_type: 'panel', entity_ref: 'p1', filename: 'labs.pdf', mime_type: 'application/pdf', data_base64: sharedBytes,
    }));
    assert.equal(artA.status, 201);
    assert.equal(artB.status, 201);

    const getA = await srv.call(`/api/v1/extensions/dexa/artifacts/${artA.json.sha256}`);
    const getB = await srv.call(`/api/v1/extensions/blood-tests/artifacts/${artB.json.sha256}`);
    assert.equal(getA.status, 200);
    assert.equal(getB.status, 200);
    assert.equal(getA.raw, '%PDF-1.4 identical-bytes');
    assert.equal(getB.raw, '%PDF-1.4 identical-bytes');
  } finally {
    await srv.stop();
  }
});
