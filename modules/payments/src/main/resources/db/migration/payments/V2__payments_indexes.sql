-- Index changes for payments.intents, built CONCURRENTLY so writes go on
-- meanwhile; that can't run in a transaction, hence the .conf file. IF [NOT]
-- EXISTS: a build that failed half-way leaves an invalid index, which has to
-- be dropped by hand before this runs again.
--
--   - (id, tenant_id) unique: the target of the idempotency keys' composite
--     foreign key (V3), so a key can't point at another tenant's payment.
--   - A customer's payments: led by tenant_id like every index the
--     application's queries use, so the row-level policy is answered from the
--     index instead of being evaluated row by row.
--   - Payments in flight: V1's index held updated_at, which the guard trigger
--     sets on every update, so no update of a pending or processing payment
--     could be HOT. Ordered by id instead: a uuidv7 is its creation time, and
--     it never changes.

SET lock_timeout = '5s';

CREATE UNIQUE INDEX CONCURRENTLY IF NOT EXISTS intents_id_tenant_key
    ON payments.intents (id, tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS intents_tenant_account_id_idx
    ON payments.intents (tenant_id, account_id, id);
DROP INDEX CONCURRENTLY IF EXISTS payments.intents_account_id_idx;

CREATE INDEX CONCURRENTLY IF NOT EXISTS intents_in_flight_by_id_idx
    ON payments.intents (id) WHERE status IN ('pending', 'processing');
DROP INDEX CONCURRENTLY IF EXISTS payments.intents_in_flight_idx;
