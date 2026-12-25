-- Row-level security for the webhooks schema. Conventions (tenant setting,
-- current_tenant(), FORCE, the fintech_app and fintech_jobs roles) as in
-- customers V2.
--
-- The dispatcher sees every tenant, so it connects as fintech_jobs. It
-- works in three steps, and only the first and last use the database; V1's
-- header shows step 1. Each step is its own transaction: the connection is
-- free while the receiver is called.
--
--   1. Reserve due deliveries (V1's query). Moving next_attempt_at is the
--      reservation; first mark as dead the due rows that already have the
--      most attempts, so a delivery that crashes its dispatcher ends too.
--   2. Commit, then send, with a timeout well below the reservation for all
--      the deliveries reserved together.
--   3. Record the result only if the reservation is still ours, with the
--      attempts that step 1 returned:
--
--        UPDATE webhooks.deliveries
--           SET status = 'delivered', delivered_at = now(), last_status_code = $3
--         WHERE id = $1 AND attempts = $2 AND status = 'pending';
--
--      Zero rows: another dispatcher took it over after the reservation
--      ran out. Log it; it isn't an error.
--
-- Deliveries arrive at least once, so sometimes twice: send the delivery's
-- event id, which the receiver uses to ignore one it has seen.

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

CREATE FUNCTION webhooks.current_tenant() RETURNS uuid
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

ALTER TABLE webhooks.endpoints ENABLE ROW LEVEL SECURITY;
ALTER TABLE webhooks.endpoints FORCE ROW LEVEL SECURITY;
CREATE POLICY endpoints_tenant ON webhooks.endpoints
    USING (tenant_id = webhooks.current_tenant());
CREATE POLICY endpoints_jobs ON webhooks.endpoints TO fintech_jobs
    USING (true);

ALTER TABLE webhooks.events ENABLE ROW LEVEL SECURITY;
ALTER TABLE webhooks.events FORCE ROW LEVEL SECURITY;
CREATE POLICY events_tenant ON webhooks.events
    USING (tenant_id = webhooks.current_tenant());
CREATE POLICY events_jobs ON webhooks.events TO fintech_jobs
    USING (true);

ALTER TABLE webhooks.deliveries ENABLE ROW LEVEL SECURITY;
ALTER TABLE webhooks.deliveries FORCE ROW LEVEL SECURITY;
CREATE POLICY deliveries_tenant ON webhooks.deliveries
    USING (tenant_id = webhooks.current_tenant());
CREATE POLICY deliveries_jobs ON webhooks.deliveries TO fintech_jobs
    USING (true);

GRANT USAGE ON SCHEMA webhooks TO fintech_app, fintech_jobs;
-- Endpoints are disabled, not deleted: their deliveries refer to them.
GRANT SELECT, INSERT, UPDATE ON webhooks.endpoints TO fintech_app;
GRANT SELECT, INSERT ON webhooks.events TO fintech_app;
-- UPDATE: a tenant replays a dead delivery by hand.
GRANT SELECT, INSERT, UPDATE ON webhooks.deliveries TO fintech_app;
-- The dispatcher reads endpoints and events, and the cleanup job deletes
-- delivered deliveries and then their events, in batches.
GRANT SELECT ON webhooks.endpoints TO fintech_jobs;
GRANT SELECT, DELETE ON webhooks.events TO fintech_jobs;
GRANT SELECT, UPDATE, DELETE ON webhooks.deliveries TO fintech_jobs;
