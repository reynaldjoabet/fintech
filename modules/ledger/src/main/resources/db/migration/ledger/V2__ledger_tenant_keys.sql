-- The unique index that lets ledger.balances carry its account's tenant
-- (V3). Built CONCURRENTLY, so it doesn't block writes to a table in use;
-- that can't run in a transaction, hence V2__ledger_tenant_keys.sql.conf.
-- IF NOT EXISTS: a build that failed half-way leaves an invalid index, which
-- has to be dropped by hand before this runs again.

SET lock_timeout = '5s';

CREATE UNIQUE INDEX CONCURRENTLY IF NOT EXISTS accounts_id_tenant_key
    ON ledger.accounts (id, tenant_id);
