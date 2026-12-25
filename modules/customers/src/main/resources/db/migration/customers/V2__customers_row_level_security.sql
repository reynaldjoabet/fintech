-- Row-level security for the customers schema: a query sees and writes only
-- the rows of the tenant its transaction set, so a forgotten
-- `WHERE tenant_id = ...` can't leak another tenant's customers.
--
-- Conventions shared by every module's V2 (customers is the reference copy):
--   - The application sets the tenant per transaction, with a bound parameter:
--       SELECT set_config('app.current_tenant_id', $1, true)
--     `true` makes it local to the transaction, so a pooled connection never
--     carries a tenant into the next one.
--   - <schema>.current_tenant() reads it, and raises SQLSTATE TN001 when none
--     is set. A missing tenant is a bug in our code (log it, answer 500), not
--     an empty result. Each schema has its own copy, so modules stay
--     independent of each other's migrations.
--   - ENABLE and FORCE: FORCE applies the policy to the tables' owner too, so
--     a later migration that changes existing rows must set a tenant first.
--   - Three database users:
--       the owner       runs migrations and owns the tables;
--       fintech_app     what the application logs in as (granted this role):
--                       owns nothing, no SUPERUSER, no BYPASSRLS;
--       fintech_jobs    the few jobs that cross tenants (provider callbacks,
--                       dispatchers, sweepers): a policy of its own on just the
--                       tables those jobs use, with just the rights they need.
--     The roles are NOLOGIN groups: the deployment grants them to the real
--     login users. Never GRANT ALL: it includes TRUNCATE, which ignores RLS.

SET LOCAL lock_timeout = '5s';

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'fintech_app') THEN
        CREATE ROLE fintech_app NOLOGIN NOSUPERUSER NOBYPASSRLS;
    END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'fintech_jobs') THEN
        CREATE ROLE fintech_jobs NOLOGIN NOSUPERUSER NOBYPASSRLS;
    END IF;
END
$$;

CREATE FUNCTION customers.current_tenant() RETURNS uuid
LANGUAGE plpgsql STABLE PARALLEL SAFE AS $$
DECLARE
    tenant text := NULLIF(current_setting('app.current_tenant_id', true), '');
BEGIN
    IF tenant IS NULL THEN
        RAISE EXCEPTION 'no tenant is set in this transaction' USING ERRCODE = 'TN001';
    END IF;
    RETURN tenant::uuid;
END
$$;

ALTER TABLE customers.customers ENABLE ROW LEVEL SECURITY;
ALTER TABLE customers.customers FORCE ROW LEVEL SECURITY;
-- Called directly, not as (SELECT current_tenant()), so the TN001 check runs
-- even when no row is looked at. No WITH CHECK: USING covers new rows too.
CREATE POLICY customers_tenant ON customers.customers
    USING (tenant_id = customers.current_tenant());

ALTER TABLE customers.verifications ENABLE ROW LEVEL SECURITY;
ALTER TABLE customers.verifications FORCE ROW LEVEL SECURITY;
CREATE POLICY verifications_tenant ON customers.verifications
    USING (tenant_id = customers.current_tenant());
-- Provider callbacks carry the provider's id, not our tenant: they find the
-- verification by (provider, provider_ref) and record the decision.
CREATE POLICY verifications_jobs ON customers.verifications TO fintech_jobs
    USING (true);

GRANT USAGE ON SCHEMA customers TO fintech_app, fintech_jobs;
-- Customers are closed, never deleted.
GRANT SELECT, INSERT, UPDATE ON customers.customers TO fintech_app;
GRANT SELECT, INSERT, UPDATE ON customers.verifications TO fintech_app;
GRANT SELECT, UPDATE ON customers.verifications TO fintech_jobs;

-- (provider, provider_ref) stays unique across tenants on purpose: the
-- provider assigns the ref, not a tenant, so it tells a tenant nothing, and
-- the callback needs it to name exactly one verification.
