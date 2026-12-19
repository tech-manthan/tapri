-- Security review, round 2 (docs/security/report.md).

-- A number that deleted its account can't make a new one straight away, so
-- deleting doesn't wipe a pause, a report history or today's used skips.
-- Kept 30 days (see run_retention). Only the keyed hash, never the number.
CREATE TABLE account_deletions (
    phone_hash  BYTEA NOT NULL,
    deleted_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX account_deletions_phone ON account_deletions(phone_hash, deleted_at);

-- Refunds and chargebacks: a voided purchase is taken back once.
ALTER TABLE purchases ADD COLUMN voided_at TIMESTAMPTZ;
-- When a subscription token was last checked with Google (renewals reuse it).
ALTER TABLE purchases ADD COLUMN checked_at TIMESTAMPTZ;

CREATE INDEX match_log_open ON match_log(user_a, user_b) WHERE ended_at IS NULL;
-- How many coins a purchase added, so a refund takes back the same amount.
ALTER TABLE purchases ADD COLUMN granted_coins INT;
