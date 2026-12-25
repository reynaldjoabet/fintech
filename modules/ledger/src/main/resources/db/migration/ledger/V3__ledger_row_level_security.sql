-- Row-level security for the ledger schema. Conventions (tenant setting,
-- current_tenant(), FORCE, the fintech_app role) as in customers V2. No job
-- crosses tenants here: a worker that posts for a payment sets the payment's
-- tenant first.
--
-- Also:
--   - ledger.balances gets tenant_id, so it can have a policy like every
--     other table. It is filled from the account, and a composite foreign key
--     keeps it equal to the account's. The table has one row per account,
--     and filling it already rewrites every row under this migration's lock,
--     so the checks are added valid rather than NOT VALID plus a separate
--     validation. They come before the policies: a validation reads the
--     table under row-level security, which FORCE applies to the owner too.
--   - The application may write balances only through the postings trigger.
--     It gets INSERT and UPDATE on the table because triggers run as the
--     caller; a guard trigger refuses any write that doesn't come from one.
--   - post_journal decided "created" by comparing the journal's transaction
--     with the current one, so posting the same external_ref twice in one
--     transaction booked the entries twice. It now asks ON CONFLICT whether
--     the row is new (RETURNING old.id IS NULL, PostgreSQL 19).

SET LOCAL lock_timeout = '5s';

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'fintech_app') THEN
        CREATE ROLE fintech_app NOLOGIN NOSUPERUSER NOBYPASSRLS;
    END IF;
END
$$;

CREATE FUNCTION ledger.current_tenant() RETURNS uuid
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
-- balances.tenant_id
-- ---------------------------------------------------------------------------
ALTER TABLE ledger.accounts
    ADD CONSTRAINT accounts_id_tenant_key UNIQUE USING INDEX accounts_id_tenant_key;

-- First, so its lock keeps the previous release from opening balances
-- without a tenant until this commits.
ALTER TABLE ledger.balances ADD COLUMN tenant_id uuid;

CREATE OR REPLACE FUNCTION ledger.open_balance() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO ledger.balances (account_id, tenant_id) VALUES (NEW.id, NEW.tenant_id);
    RETURN NULL;
END;
$$;

-- One row per account; a large table would be filled in batches instead.
UPDATE ledger.balances b
   SET tenant_id = a.tenant_id
  FROM ledger.accounts a
 WHERE a.id = b.account_id
   AND b.tenant_id IS NULL;

ALTER TABLE ledger.balances
    ADD CONSTRAINT balances_tenant_id_not_null NOT NULL tenant_id;
ALTER TABLE ledger.balances
    ADD CONSTRAINT balances_account_tenant_fk
        FOREIGN KEY (account_id, tenant_id) REFERENCES ledger.accounts (id, tenant_id);

-- After the fill above, which is a direct write.
CREATE FUNCTION ledger.guard_balance() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    -- 1 is a statement of the caller's; 2 or more, a statement run by a trigger.
    IF pg_trigger_depth() < 2 THEN
        RAISE EXCEPTION 'ledger.balances is maintained by postings; post a journal instead'
            USING ERRCODE = 'restrict_violation';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER balances_guard
    BEFORE INSERT OR UPDATE ON ledger.balances
    FOR EACH ROW EXECUTE FUNCTION ledger.guard_balance();

-- ---------------------------------------------------------------------------
-- policies and grants
-- ---------------------------------------------------------------------------
ALTER TABLE ledger.accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE ledger.accounts FORCE ROW LEVEL SECURITY;
CREATE POLICY accounts_tenant ON ledger.accounts
    USING (tenant_id = ledger.current_tenant());

ALTER TABLE ledger.balances ENABLE ROW LEVEL SECURITY;
ALTER TABLE ledger.balances FORCE ROW LEVEL SECURITY;
CREATE POLICY balances_tenant ON ledger.balances
    USING (tenant_id = ledger.current_tenant());

ALTER TABLE ledger.journals ENABLE ROW LEVEL SECURITY;
ALTER TABLE ledger.journals FORCE ROW LEVEL SECURITY;
CREATE POLICY journals_tenant ON ledger.journals
    USING (tenant_id = ledger.current_tenant());

ALTER TABLE ledger.postings ENABLE ROW LEVEL SECURITY;
ALTER TABLE ledger.postings FORCE ROW LEVEL SECURITY;
CREATE POLICY postings_tenant ON ledger.postings
    USING (tenant_id = ledger.current_tenant());

GRANT USAGE ON SCHEMA ledger TO fintech_app;
-- allow_negative is the one column of an account that may change.
GRANT SELECT, INSERT, UPDATE ON ledger.accounts TO fintech_app;
GRANT SELECT, INSERT, UPDATE ON ledger.balances TO fintech_app;
GRANT SELECT, INSERT ON ledger.journals TO fintech_app;
GRANT SELECT, INSERT ON ledger.postings TO fintech_app;
GRANT EXECUTE ON FUNCTION ledger.post_journal TO fintech_app;

-- ---------------------------------------------------------------------------
-- post_journal: "created" from ON CONFLICT
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION ledger.post_journal(
    p_tenant_id    uuid,
    p_type         text,
    p_external_ref text,
    p_account_ids  uuid[],
    p_directions   text[],
    p_amounts      bigint[],
    p_currencies   text[],
    p_value_date   date  DEFAULT current_date,
    p_metadata     jsonb DEFAULT '{}',
    p_reverses     uuid  DEFAULT NULL,
    OUT journal_id uuid,
    OUT created    boolean
)
LANGUAGE plpgsql AS $$
BEGIN
    -- On a conflict, return the existing journal in the same round trip;
    -- old is NULL only when this statement inserted the row. The policy
    -- refuses a p_tenant_id that isn't the transaction's tenant.
    INSERT INTO ledger.journals AS j (tenant_id, type, external_ref, value_date, metadata, reverses)
    VALUES (p_tenant_id, p_type, p_external_ref, p_value_date, p_metadata, p_reverses)
    ON CONFLICT (tenant_id, external_ref) DO SELECT
    RETURNING j.id, old.id IS NULL
         INTO journal_id, created;

    IF NOT created THEN
        -- A retry must ask for exactly what was posted.
        IF EXISTS (
            (SELECT p.account_id, p.direction, p.amount_minor, p.currency
               FROM ledger.postings p WHERE p.journal_id = post_journal.journal_id
             EXCEPT ALL
             SELECT * FROM unnest(p_account_ids, p_directions, p_amounts, p_currencies))
            UNION ALL
            (SELECT * FROM unnest(p_account_ids, p_directions, p_amounts, p_currencies)
             EXCEPT ALL
             SELECT p.account_id, p.direction, p.amount_minor, p.currency
               FROM ledger.postings p WHERE p.journal_id = post_journal.journal_id)
        ) THEN
            RAISE EXCEPTION 'external_ref % was already posted with different entries', p_external_ref
                USING ERRCODE = 'unique_violation';
        END IF;
        RETURN;
    END IF;

    IF p_reverses IS NOT NULL AND EXISTS (
        (SELECT p.account_id,
                CASE p.direction WHEN 'debit' THEN 'credit' ELSE 'debit' END,
                p.amount_minor, p.currency
           FROM ledger.postings p WHERE p.journal_id = p_reverses
         EXCEPT ALL
         SELECT * FROM unnest(p_account_ids, p_directions, p_amounts, p_currencies))
        UNION ALL
        (SELECT * FROM unnest(p_account_ids, p_directions, p_amounts, p_currencies)
         EXCEPT ALL
         SELECT p.account_id,
                CASE p.direction WHEN 'debit' THEN 'credit' ELSE 'debit' END,
                p.amount_minor, p.currency
           FROM ledger.postings p WHERE p.journal_id = p_reverses)
    ) THEN
        RAISE EXCEPTION 'a reversal must mirror journal % exactly', p_reverses
            USING ERRCODE = 'check_violation';
    END IF;

    -- Account order is the lock order of the balance rows: see V1's header.
    INSERT INTO ledger.postings (journal_id, tenant_id, account_id, direction, amount_minor, currency)
    SELECT post_journal.journal_id, p_tenant_id, t.account_id, t.direction, t.amount_minor, t.currency
      FROM unnest(p_account_ids, p_directions, p_amounts, p_currencies)
           AS t(account_id, direction, amount_minor, currency)
     ORDER BY t.account_id;
END;
$$;
