-- Row-level security for the payments schema. Conventions (tenant setting,
-- current_tenant(), FORCE, the fintech_app and fintech_jobs roles) as in
-- customers V2. After V4, whose validation has to read every tenant's rows.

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

CREATE FUNCTION payments.current_tenant() RETURNS uuid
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

-- ---------------------------------------------------------------------------
-- policies and grants
-- ---------------------------------------------------------------------------
ALTER TABLE payments.intents ENABLE ROW LEVEL SECURITY;
ALTER TABLE payments.intents FORCE ROW LEVEL SECURITY;
CREATE POLICY intents_tenant ON payments.intents
    USING (tenant_id = payments.current_tenant());
-- Workers that move payments in flight forward, and rail callbacks that find
-- a payment by (rail, rail_ref). (rail, rail_ref) stays unique across
-- tenants on purpose: the rail assigns it, and a callback must name exactly
-- one payment.
CREATE POLICY intents_jobs ON payments.intents TO fintech_jobs
    USING (true);

ALTER TABLE payments.idempotency_keys ENABLE ROW LEVEL SECURITY;
ALTER TABLE payments.idempotency_keys FORCE ROW LEVEL SECURITY;
CREATE POLICY idempotency_keys_tenant ON payments.idempotency_keys
    USING (tenant_id = payments.current_tenant());
-- The sweeper that deletes expired keys.
CREATE POLICY idempotency_keys_jobs ON payments.idempotency_keys TO fintech_jobs
    USING (true);

GRANT USAGE ON SCHEMA payments TO fintech_app, fintech_jobs;
-- Payments are canceled or failed, never deleted (and a trigger refuses it).
GRANT SELECT, INSERT, UPDATE ON payments.intents TO fintech_app;
GRANT SELECT, INSERT, UPDATE ON payments.idempotency_keys TO fintech_app;
GRANT SELECT, UPDATE ON payments.intents TO fintech_jobs;
GRANT SELECT, DELETE ON payments.idempotency_keys TO fintech_jobs;
