-- Checks the existing idempotency keys against the foreign key V3 added NOT
-- VALID. Its own transaction: validating scans the table but takes a lock
-- that doesn't block reads or writes.

SET LOCAL lock_timeout = '5s';

ALTER TABLE payments.idempotency_keys VALIDATE CONSTRAINT idempotency_keys_intent_fk;
