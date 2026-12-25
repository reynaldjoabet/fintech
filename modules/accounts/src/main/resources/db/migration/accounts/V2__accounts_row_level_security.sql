-- Row-level security for the accounts schema. Conventions (tenant setting,
-- current_tenant(), FORCE, the fintech_app and fintech_jobs roles) as in
-- customers V2.

SET LOCAL lock_timeout = '5s';

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'fintech_app') THEN
        CREATE ROLE fintech_app NOLOGIN NOSUPERUSER NOBYPASSRLS;
    END IF;
END
$$;

CREATE FUNCTION accounts.current_tenant() RETURNS uuid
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

ALTER TABLE accounts.products ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounts.products FORCE ROW LEVEL SECURITY;
CREATE POLICY products_tenant ON accounts.products
    USING (tenant_id = accounts.current_tenant());

ALTER TABLE accounts.accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounts.accounts FORCE ROW LEVEL SECURITY;
CREATE POLICY accounts_tenant ON accounts.accounts
    USING (tenant_id = accounts.current_tenant());

GRANT USAGE ON SCHEMA accounts TO fintech_app;
-- Products are retired and accounts closed, never deleted.
GRANT SELECT, INSERT, UPDATE ON accounts.products TO fintech_app;
GRANT SELECT, INSERT, UPDATE ON accounts.accounts TO fintech_app;
