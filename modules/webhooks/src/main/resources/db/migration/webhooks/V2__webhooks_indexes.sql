-- Index changes for webhooks.deliveries, built CONCURRENTLY so the outbox
-- keeps taking writes; that can't run in a transaction, hence the .conf file.
-- IF [NOT] EXISTS: a build that failed half-way leaves an invalid index,
-- which has to be dropped by hand before this runs again.
--
--   - An endpoint's deliveries: led by tenant_id like every index the
--     application's queries use, so the row-level policy (V3) is answered
--     from the index instead of being evaluated row by row.
--   - Delivered rows, for the cleanup job, which deletes them after some
--     days in batches. Partial, so it costs nothing while a delivery is
--     pending; without it each batch would read the whole table.

SET lock_timeout = '5s';

CREATE INDEX CONCURRENTLY IF NOT EXISTS deliveries_tenant_endpoint_id_idx
    ON webhooks.deliveries (tenant_id, endpoint_id, id);
DROP INDEX CONCURRENTLY IF EXISTS webhooks.deliveries_endpoint_id_idx;

CREATE INDEX CONCURRENTLY IF NOT EXISTS deliveries_delivered_at_idx
    ON webhooks.deliveries (delivered_at) WHERE status = 'delivered';
