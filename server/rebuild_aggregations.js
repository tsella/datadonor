const { getDb } = require('./db');
const logger = require('./logger');

async function rebuildAggregations() {
    let db;
    let inTransaction = false;
    try {
        logger.info('Connecting to database and running migrations...');
        db = await getDb();

        logger.info('Rebuilding daily_sync_stats atomically inside a transaction...');
        await db.run('BEGIN IMMEDIATE TRANSACTION');
        inTransaction = true;

        await db.run('DELETE FROM daily_sync_stats');

        // Must match the ingestion path's bucketing (substr(start_date, 1, 10)); date()
        // would convert offsets to UTC and shift buckets relative to live inserts.
        const result = await db.run(`
            INSERT INTO daily_sync_stats (device_id, date_bucket, data_type, record_count)
            SELECT device_id, substr(start_date, 1, 10), data_type, COUNT(*)
            FROM health_metrics
            GROUP BY device_id, substr(start_date, 1, 10), data_type;
        `);

        await db.run('COMMIT');
        inTransaction = false;

        logger.info(`Successfully rebuilt aggregations. Processed data into ${result.changes} daily buckets.`);
        await db.close();
        logger.info('Done.');
        process.exit(0);
    } catch (err) {
        if (db && inTransaction) {
            try {
                await db.run('ROLLBACK');
            } catch (rollbackErr) {
                logger.error(`Rollback failed: ${rollbackErr.message}`);
            }
        }
        if (db) {
            try {
                await db.close();
            } catch (_) {
                // Ignore close error on exit path
            }
        }
        // Exit non-zero so a failed rebuild doesn't look like a success to callers.
        logger.error(`Failed to rebuild aggregations: ${err.message}`);
        process.exit(1);
    }
}

if (require.main === module) {
    rebuildAggregations();
}

module.exports = { rebuildAggregations };
