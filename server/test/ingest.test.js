'use strict';
/**
 * Ingestion. The properties that matter are the ones the client relies on for
 * retries: a re-sent payload must not duplicate rows, must not inflate the
 * additive stats table, and a delete must not cross the device boundary.
 */
const test = require('node:test');
const assert = require('node:assert');
const sqlite3 = require('sqlite3');
const { startServer, samplePayload } = require('./helpers');

let srv;
test.before(async () => { srv = await startServer(); });
test.after(async () => { if (srv) await srv.stop(); });

function query(file, sql, params = []) {
  return new Promise((resolve, reject) => {
    const db = new sqlite3.Database(file, sqlite3.OPEN_READONLY);
    db.all(sql, params, (err, rows) => {
      db.close();
      if (err) reject(err);
      else resolve(rows);
    });
  });
}

const post = (payload, extraHeaders = {}) =>
  srv.call('/api/v1/health-sync/post', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', ...extraHeaders },
    body: JSON.stringify(payload),
  });

test('a new payload is inserted and counted', async () => {
  const res = await post(samplePayload('device-a'));
  assert.strictEqual(res.status, 201);
  assert.strictEqual(res.json.inserted, 5);
  assert.strictEqual(res.json.duplicates, 0);

  const rows = await query(srv.dbFile, 'SELECT COUNT(*) AS n FROM health_metrics');
  assert.strictEqual(rows[0].n, 5);
});

test('a re-sent payload changes nothing and inflates no stats', async () => {
  const again = await post(samplePayload('device-a'));
  assert.strictEqual(again.status, 201);
  assert.strictEqual(again.json.inserted, 0);
  assert.strictEqual(again.json.duplicates, 5);

  const rows = await query(srv.dbFile, 'SELECT COUNT(*) AS n FROM health_metrics');
  assert.strictEqual(rows[0].n, 5, 'no duplicate rows');

  const stats = await query(
    srv.dbFile,
    'SELECT data_type, record_count FROM daily_sync_stats WHERE device_id = ? ORDER BY data_type',
    ['device-a'],
  );
  assert.strictEqual(stats.length, 5);
  for (const row of stats) {
    assert.strictEqual(row.record_count, 1, `${row.data_type} counted once`);
  }
});

test('a duplicate inside one payload lands once', async () => {
  const payload = samplePayload('device-b');
  payload.data.push({ ...payload.data[0], value: '999' }); // same uuid, twice

  const res = await post(payload);
  assert.strictEqual(res.status, 201);
  assert.strictEqual(res.json.inserted, 5);
  assert.strictEqual(res.json.duplicates, 1);

  const rows = await query(
    srv.dbFile,
    'SELECT COUNT(*) AS n FROM health_metrics WHERE device_id = ?',
    ['device-b'],
  );
  assert.strictEqual(rows[0].n, 5);
});

test('a record without a uuid is refused', async () => {
  const payload = samplePayload('device-c');
  delete payload.data[2].uuid;
  const res = await post(payload);
  assert.strictEqual(res.status, 400);
  assert.match(res.json.error, /uuid \(index 2/);
});

test('a record with a malformed start_date is refused', async () => {
  const payload = samplePayload('device-c');
  payload.data[1].start_date = 'yesterday';
  const res = await post(payload);
  assert.strictEqual(res.status, 400);
  assert.match(res.json.error, /start_date/);
});

test('a payload that is not the expected shape is refused', async () => {
  const res = await post({ device_id: 'device-c', data: 'nope' });
  assert.strictEqual(res.status, 400);
  assert.match(res.json.error, /schema/);
});

test('a delete from another device leaves the row alone', async () => {
  const victim = samplePayload('device-d').data[0];
  const payload = samplePayload('device-d');
  payload.data = [victim];
  payload.device_id = 'device-d';
  assert.strictEqual((await post(payload)).json.inserted, 1);

  const hostile = {
    device_id: 'device-e',
    data: [],
    deleted_uuids: [victim.uuid],
    anchors: {},
  };
  const res = await post(hostile);
  assert.strictEqual(res.status, 201);
  assert.strictEqual(res.json.deleted, 0);

  const rows = await query(
    srv.dbFile,
    'SELECT COUNT(*) AS n FROM health_metrics WHERE uuid = ?',
    [victim.uuid],
  );
  assert.strictEqual(rows[0].n, 1, 'row still present');
});

test('the owning device can delete its own row and stats decrement accordingly', async () => {
  const res = await post({
    device_id: 'device-d',
    data: [],
    deleted_uuids: [samplePayload('device-d').data[0].uuid],
    anchors: {},
  });
  assert.strictEqual(res.json.deleted, 1);

  const stats = await query(
    srv.dbFile,
    'SELECT record_count FROM daily_sync_stats WHERE device_id = ?',
    ['device-d'],
  );
  assert.strictEqual(stats[0].record_count, 0, 'daily_sync_stats decremented to 0');

  const cp = await srv.call('/api/v1/health-sync/checkpoint', {
    headers: { 'X-Device-ID': 'device-d' },
  });
  assert.strictEqual(cp.json.total_records, 0, 'checkpoint total_records reflects deletion');
});

test('a record without a type, end_date, or value is refused with 400', async () => {
  const noType = samplePayload('device-c');
  delete noType.data[0].type;
  assert.strictEqual((await post(noType)).status, 400);

  const noEnd = samplePayload('device-c');
  delete noEnd.data[0].end_date;
  assert.strictEqual((await post(noEnd)).status, 400);

  const noVal = samplePayload('device-c');
  delete noVal.data[0].value;
  assert.strictEqual((await post(noVal)).status, 400);
});

test('anchors come back through the checkpoint endpoint', async () => {
  const res = await srv.call('/api/v1/health-sync/checkpoint', {
    headers: { 'X-Device-ID': 'device-a' },
  });
  assert.strictEqual(res.status, 200);
  assert.strictEqual(res.json.checkpoints.HKQuantityTypeIdentifierStepCount, 'anchor-1');
  assert.strictEqual(res.json.total_records, 5);
});

test('stats buckets are explicit, not guessed from the type name', async () => {
  await post({
    device_id: 'device-stats',
    data: [
      { uuid: 's1', type: 'HKQuantityTypeIdentifierHeartRate', start_date: '2026-10-17T01:00:00Z', end_date: '2026-10-17T01:05:00Z', value: '60', source: 'w' },
      { uuid: 's2', type: 'HKQuantityTypeIdentifierHeartRateVariabilitySDNN', start_date: '2026-10-17T02:00:00Z', end_date: '2026-10-17T02:05:00Z', value: '70', source: 'w' },
      { uuid: 's3', type: 'HKCategoryTypeIdentifierSleepAnalysis', start_date: '2026-10-17T03:00:00Z', end_date: '2026-10-17T03:05:00Z', value: '3', source: 'w' },
      { uuid: 's4', type: 'HKQuantityTypeIdentifierSomeFutureType', start_date: '2026-10-17T04:00:00Z', end_date: '2026-10-17T04:05:00Z', value: '1', source: 'w' },
    ],
    anchors: {},
  });

  const res = await srv.call('/api/v1/health-sync/stats?timeScale=days', {
    headers: { 'X-Device-ID': 'device-stats' },
  });
  assert.strictEqual(res.status, 200);
  const byDate = new Map(res.json.stats.map((s) => [s.type, s.count]));
  assert.strictEqual(byDate.get('Heart Rate'), 2, 'HR and SDNN share a bucket');
  assert.strictEqual(byDate.get('Sleep'), 1);
  assert.strictEqual(byDate.has('Other'), false, 'unknown type is dropped, not bucketed');
  assert.strictEqual(res.json.total_records, 4, 'total_records includes all stored types');
});

test('scope=all reconstructs full archive history for a restored or reinstalled device', async () => {
  // Simulate a reinstalled iPhone with a fresh X-Device-ID that has zero rows of its own.
  const deviceOnly = await srv.call('/api/v1/health-sync/stats?timeScale=months', {
    headers: { 'X-Device-ID': 'device-reinstalled' },
  });
  assert.strictEqual(deviceOnly.status, 200);
  assert.strictEqual(deviceOnly.json.stats.length, 0);
  assert.strictEqual(deviceOnly.json.total_records, 0);

  const restored = await srv.call('/api/v1/health-sync/stats?timeScale=months&scope=all', {
    headers: { 'X-Device-ID': 'device-reinstalled' },
  });
  assert.strictEqual(restored.status, 200);
  assert.ok(restored.json.stats.length > 0, 'reconstructs historical monthly buckets');
  // Prior tests inserted: device-a (5), device-b (5), device-d (1 inserted - 1 deleted = 0), device-stats (4) => 14
  assert.strictEqual(restored.json.total_records, 14);

  const restoredDays = await srv.call('/api/v1/health-sync/stats?timeScale=days&scope=all');
  assert.strictEqual(restoredDays.status, 200);
  assert.strictEqual(restoredDays.json.total_records, 14);

  const invalidScope = await srv.call('/api/v1/health-sync/stats?timeScale=months&scope=bogus', {
    headers: { 'X-Device-ID': 'device-reinstalled' },
  });
  assert.strictEqual(invalidScope.status, 400);
});

function runSql(file, sql, params = []) {
  return new Promise((resolve, reject) => {
    const db = new sqlite3.Database(file, sqlite3.OPEN_READWRITE);
    db.run(sql, params, function (err) {
      db.close();
      if (err) reject(err);
      else resolve(this);
    });
  });
}

test('impossible calendar ISO dates are rejected with 400 on ingest', async () => {
  for (const badDate of [
    '2026-99-99T00:00:00Z',
    '2026-02-31T00:00:00Z',
    '2026-02-29T00:00:00Z',
    '2026-04-31T12:00:00Z',
    '2026-10-17T25:00:00Z',
  ]) {
    const badStart = samplePayload('device-bad-dates');
    badStart.data[0].start_date = badDate;
    const resStart = await post(badStart);
    assert.strictEqual(resStart.status, 400, `start_date=${badDate} should be rejected`);
    assert.match(resStart.json.error, /start_date/);

    const badEnd = samplePayload('device-bad-dates');
    badEnd.data[0].end_date = badDate;
    const resEnd = await post(badEnd);
    assert.strictEqual(resEnd.status, 400, `end_date=${badDate} should be rejected`);
    assert.match(resEnd.json.error, /end_date/);
  }

  // Valid leap-day and non-UTC offset timestamps crossing UTC midnight remain accepted.
  const validEdge = await post({
    device_id: 'device-valid-edge-dates',
    data: [
      {
        uuid: 'edge-leap-1',
        type: 'HKQuantityTypeIdentifierHeartRate',
        start_date: '2024-02-29T12:00:00Z',
        end_date: '2024-02-29T12:05:00Z',
        value: '62',
        source: 'w',
      },
      {
        uuid: 'edge-offset-1',
        type: 'HKQuantityTypeIdentifierStepCount',
        start_date: '2026-10-17T23:30:00-05:00',
        end_date: '2026-10-17T23:35:00-05:00',
        value: '120',
        source: 'w',
      },
    ],
    anchors: {},
  });
  assert.strictEqual(validEdge.status, 201);
  assert.strictEqual(validEdge.json.inserted, 2);
});

test('stats endpoint stays 200 and does not crash when malformed date_bucket rows exist in SQLite', async () => {
  await runSql(
    srv.dbFile,
    'INSERT OR IGNORE INTO devices (device_id, name) VALUES (?, ?)',
    ['device-corrupt-db', 'Legacy Device'],
  );
  // Seed one valid row plus pre-existing corrupt rows whose date(...) evaluates to NULL in SQLite.
  await runSql(
    srv.dbFile,
    'INSERT INTO daily_sync_stats (device_id, date_bucket, data_type, record_count) VALUES (?, ?, ?, ?)',
    ['device-corrupt-db', '2026-10-17', 'HKQuantityTypeIdentifierHeartRate', 3],
  );
  await runSql(
    srv.dbFile,
    'INSERT INTO daily_sync_stats (device_id, date_bucket, data_type, record_count) VALUES (?, ?, ?, ?)',
    ['device-corrupt-db', '2026-99-99', 'HKQuantityTypeIdentifierHeartRate', 5],
  );
  await runSql(
    srv.dbFile,
    'INSERT INTO daily_sync_stats (device_id, date_bucket, data_type, record_count) VALUES (?, ?, ?, ?)',
    ['device-corrupt-db', 'not-a-date', 'HKQuantityTypeIdentifierStepCount', 2],
  );

  for (const timeScale of ['days', 'weeks', 'months']) {
    const devRes = await srv.call(`/api/v1/health-sync/stats?timeScale=${timeScale}`, {
      headers: { 'X-Device-ID': 'device-corrupt-db' },
    });
    assert.strictEqual(devRes.status, 200, `device scope timeScale=${timeScale} must return 200`);
    assert.strictEqual(devRes.json.stats.length, 1);
    assert.strictEqual(devRes.json.stats[0].type, 'Heart Rate');
    assert.strictEqual(devRes.json.stats[0].count, 3);
    assert.strictEqual(devRes.json.total_records, 3);

    const allRes = await srv.call(`/api/v1/health-sync/stats?timeScale=${timeScale}&scope=all`);
    assert.strictEqual(allRes.status, 200, `all scope timeScale=${timeScale} must return 200`);
    for (const entry of allRes.json.stats) {
      assert.strictEqual(typeof entry.date, 'string');
      assert.ok(entry.date.length > 0);
    }
  }
});

test('prototype property names in data[].type and anchors never corrupt daily_sync_stats or crash', async () => {
  const res = await post({
    device_id: 'device-proto-safe',
    data: [
      { uuid: 'proto-1', type: 'toString', start_date: '2026-10-18T01:00:00Z', end_date: '2026-10-18T01:05:00Z', value: 1, source: 'w' },
      { uuid: 'proto-2', type: 'constructor', start_date: '2026-10-18T02:00:00Z', end_date: '2026-10-18T02:05:00Z', value: 2, source: 'w' },
      { uuid: 'proto-3', type: 'valueOf', start_date: '2026-10-18T03:00:00Z', end_date: '2026-10-18T03:05:00Z', value: 3, source: 'w' },
    ],
    anchors: { toString: 'anc-toString', constructor: 'anc-ctor' },
  });
  assert.strictEqual(res.status, 201);
  assert.strictEqual(res.json.inserted, 3);

  const statsRows = await query(
    srv.dbFile,
    'SELECT data_type, record_count FROM daily_sync_stats WHERE device_id = ? ORDER BY data_type',
    ['device-proto-safe'],
  );
  assert.deepStrictEqual(
    statsRows.map((r) => ({ data_type: r.data_type, record_count: r.record_count })),
    [
      { data_type: 'constructor', record_count: 1 },
      { data_type: 'toString', record_count: 1 },
      { data_type: 'valueOf', record_count: 1 },
    ],
  );

  const statsApi = await srv.call('/api/v1/health-sync/stats?timeScale=days', {
    headers: { 'X-Device-ID': 'device-proto-safe' },
  });
  assert.strictEqual(statsApi.status, 200);
  assert.strictEqual(statsApi.json.stats.length, 0, 'prototype names are treated as unknown bucket Other');
  assert.strictEqual(statsApi.json.total_records, 3);

  const cpApi = await srv.call('/api/v1/health-sync/checkpoint', {
    headers: { 'X-Device-ID': 'device-proto-safe' },
  });
  assert.strictEqual(cpApi.status, 200);
  assert.strictEqual(cpApi.json.checkpoints.toString, 'anc-toString');
  assert.strictEqual(cpApi.json.checkpoints.constructor, 'anc-ctor');
});

test('strict schema validation rejects non-scalar fields, inverted dates, and out-of-range TZ offsets with 400', async () => {
  const baseRec = {
    uuid: 'strict-1',
    type: 'HKQuantityTypeIdentifierHeartRate',
    start_date: '2026-10-18T10:00:00Z',
    end_date: '2026-10-18T10:05:00Z',
    value: 72,
    unit: 'count/min',
    source: 'Watch',
  };

  const badCases = [
    { device_id: '   ', data: [baseRec] },
    { device_id: 'dev-strict', data: [{ ...baseRec, value: { nested: 1 } }] },
    { device_id: 'dev-strict', data: [{ ...baseRec, value: '' }] },
    { device_id: 'dev-strict', data: [{ ...baseRec, unit: ['bad'] }] },
    { device_id: 'dev-strict', data: [{ ...baseRec, source: { bad: true } }] },
    { device_id: 'dev-strict', data: [{ ...baseRec, metadata: ['array-not-object'] }] },
    { device_id: 'dev-strict', data: [{ ...baseRec, start_date: '2026-10-18T10:05:00Z', end_date: '2026-10-18T10:00:00Z' }] },
    { device_id: 'dev-strict', data: [{ ...baseRec, start_date: '2026-10-18T24:00:00Z', end_date: '2026-10-19T00:05:00Z' }] },
    { device_id: 'dev-strict', data: [{ ...baseRec, start_date: '2026-10-18T10:00:00+23:59', end_date: '2026-10-18T10:05:00+23:59' }] },
    { device_id: 'dev-strict', data: [baseRec], anchors: ['not-an-object'] },
    { device_id: 'dev-strict', data: [baseRec], anchors: { HKQuantityTypeIdentifierHeartRate: 12345 } },
    { device_id: 'dev-strict', data: [baseRec], deleted_uuids: 'not-an-array' },
  ];

  for (const bad of badCases) {
    const res = await post(bad);
    assert.strictEqual(res.status, 400, `expected 400 for payload: ${JSON.stringify(bad)}`);
  }
});

test('batched multi-day deletions across >500 daily buckets decrement stats and rebuild_aggregations stays atomic', async () => {
  const fs = require('fs');
  const { execFileSync } = require('child_process');
  const path = require('path');

  // Verify SQLite file permissions were hardened to 0600 on creation.
  const mode = fs.statSync(srv.dbFile).mode & 0o777;
  assert.strictEqual(mode, 0o600, 'SQLite database file must be mode 0600');

  // Insert 520 records on 520 distinct days so deletion exercises >1 500-bucket CTE chunk.
  const startMs = Date.UTC(2024, 0, 1, 12, 0, 0);
  const records = [];
  const uuids = [];
  for (let i = 0; i < 520; i += 1) {
    const iso = new Date(startMs + i * 86400 * 1000).toISOString();
    const uuid = `bulk-del-${i}`;
    uuids.push(uuid);
    records.push({
      uuid,
      type: 'HKQuantityTypeIdentifierRestingHeartRate',
      start_date: iso,
      end_date: iso,
      value: 55,
      unit: 'count/min',
      source: 'Watch',
    });
  }

  const ins = await post({ device_id: 'device-bulk-del', data: records, anchors: {} });
  assert.strictEqual(ins.status, 201);
  assert.strictEqual(ins.json.inserted, 520);

  // Delete 510 of the 520 days in one request (plus duplicate UUIDs in deleted_uuids).
  const del = await post({
    device_id: 'device-bulk-del',
    data: [],
    deleted_uuids: [...uuids.slice(0, 510), uuids[0], uuids[1]],
    anchors: {},
  });
  assert.strictEqual(del.status, 201);
  assert.strictEqual(del.json.deleted, 510);

  const cpAfterDel = await srv.call('/api/v1/health-sync/checkpoint', {
    headers: { 'X-Device-ID': 'device-bulk-del' },
  });
  assert.strictEqual(cpAfterDel.json.total_records, 10);

  // Run rebuild_aggregations.js against the test config and confirm exact counts hold.
  execFileSync(process.execPath, [path.join(__dirname, '..', 'rebuild_aggregations.js')], {
    env: {
      ...process.env,
      DATADONOR_CONFIG: path.join(srv.dir, 'config.json'),
      DATADONOR_LOG_DIR: path.join(srv.dir, 'logs'),
    },
    stdio: 'ignore',
  });

  const cpAfterRebuild = await srv.call('/api/v1/health-sync/checkpoint', {
    headers: { 'X-Device-ID': 'device-bulk-del' },
  });
  assert.strictEqual(cpAfterRebuild.json.total_records, 10);
});
