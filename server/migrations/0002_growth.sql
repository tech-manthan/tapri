-- Phase 2 to 4 tables: Plus, coins, streaks, friends, boost.

ALTER TABLE users ADD COLUMN boost_until TIMESTAMPTZ;
ALTER TABLE users ADD COLUMN streak_days INT NOT NULL DEFAULT 0;
ALTER TABLE users ADD COLUMN streak_last DATE;

CREATE TABLE purchases (
    id              UUID PRIMARY KEY,
    user_id         UUID NOT NULL,
    product_id      TEXT NOT NULL,
    purchase_token  TEXT NOT NULL UNIQUE,   -- one grant per Play purchase
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Every coin change, for refunds and tax records.
CREATE TABLE coin_ledger (
    id          UUID PRIMARY KEY,
    user_id     UUID NOT NULL,
    delta       INT NOT NULL,
    reason      TEXT NOT NULL,
    ref         TEXT,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX coin_ledger_user ON coin_ledger(user_id, created_at);

CREATE TABLE friend_requests (
    from_user   UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    to_user     UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    room_id     TEXT,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (from_user, to_user)
);

-- Friends: the list only, never the messages. user_a < user_b.
CREATE TABLE friends (
    user_a      UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    user_b      UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (user_a, user_b)
);

CREATE TABLE gifts (
    key     TEXT PRIMARY KEY,
    name    TEXT NOT NULL,
    emoji   TEXT NOT NULL,
    cost    INT NOT NULL
);
INSERT INTO gifts (key, name, emoji, cost) VALUES
 ('chai', 'Cutting chai', '☕', 5),
 ('rose', 'Rose', '🌹', 10),
 ('samosa', 'Samosa', '🥟', 10),
 ('trophy', 'Trophy', '🏆', 30),
 ('rocket', 'Rocket', '🚀', 50);

CREATE TABLE gift_log (
    id          UUID PRIMARY KEY,
    from_user   UUID NOT NULL,
    to_user     UUID NOT NULL,
    gift_key    TEXT NOT NULL,
    room_id     TEXT,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
