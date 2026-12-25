-- An idempotency key referred to its payment by id alone, and a foreign key
-- check ignores row-level security, so a key could point at another
-- tenant's payment. It now refers to (id, tenant_id). The new key is added
-- NOT VALID, which checks new rows at once without scanning the table under
-- this migration's lock; V4 checks the existing rows, and V5 then turns on
-- row-level security (a validation reads the table under the policies, which
-- FORCE applies to the owner too).
--
-- Claiming an idempotency key (PostgreSQL 19), replacing the pattern in V1,
-- which couldn't tell a key just claimed from one whose first request is
-- still in progress (both have no response yet):
--
--   INSERT INTO payments.idempotency_keys (tenant_id, key, request_hash)
--   VALUES ($1, $2, $3)
--   ON CONFLICT (tenant_id, key) DO SELECT
--   RETURNING old.key IS NULL AS claimed, request_hash, intent_id,
--             response_status, response_body;
--
--   claimed                     ours: handle the request, then store the response
--   another request_hash        the key was reused for another request: 422
--   a stored response           replay it
--   no response yet             the first request is still in progress: 409

SET LOCAL lock_timeout = '5s';

-- ---------------------------------------------------------------------------
-- idempotency_keys -> intents, with the tenant
-- ---------------------------------------------------------------------------
ALTER TABLE payments.intents
    ADD CONSTRAINT intents_id_tenant_key UNIQUE USING INDEX intents_id_tenant_key;

ALTER TABLE payments.idempotency_keys
    DROP CONSTRAINT idempotency_keys_intent_id_fkey;
ALTER TABLE payments.idempotency_keys
    ADD CONSTRAINT idempotency_keys_intent_fk
        FOREIGN KEY (intent_id, tenant_id) REFERENCES payments.intents (id, tenant_id) NOT VALID;
