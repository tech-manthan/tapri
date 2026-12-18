-- Security fixes (see docs/security/report.md).

-- Daily caps on codes sent to, and codes tried for, one number.
ALTER TABLE otp_codes
    ADD COLUMN sends_today INT  NOT NULL DEFAULT 0,
    ADD COLUMN sends_day   DATE NOT NULL DEFAULT CURRENT_DATE,
    ADD COLUMN tries_today INT  NOT NULL DEFAULT 0,
    ADD COLUMN tries_day   DATE NOT NULL DEFAULT CURRENT_DATE;

-- Rewarded-ad grants verified by AdMob's server-side callback, one row per
-- ad view, so a callback can't be replayed.
CREATE TABLE rewarded_ssv (
    transaction_id TEXT PRIMARY KEY,
    user_id        UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    granted_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);
