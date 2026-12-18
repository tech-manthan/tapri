-- Tapri initial schema. Chat message text is never stored here, except the
-- last messages a reporter's phone attaches to a report (switchable).

CREATE TABLE users (
    id              UUID PRIMARY KEY,
    phone_hash      BYTEA UNIQUE,              -- HMAC of the phone number, for lookup and bans
    phone_enc       BYTEA,                     -- AES-GCM encrypted phone number
    dob_enc         BYTEA,                     -- AES-GCM encrypted date of birth
    nickname        TEXT,
    avatar          TEXT,
    interests       TEXT[] NOT NULL DEFAULT '{}',
    languages       TEXT[] NOT NULL DEFAULT '{}',
    region          TEXT,
    birth_year      INT,                       -- only the year, used for age-range filters
    tier            TEXT NOT NULL DEFAULT 'free',     -- free | plus
    plus_until      TIMESTAMPTZ,
    karma           INT NOT NULL DEFAULT 100,
    coins           INT NOT NULL DEFAULT 0,
    verified        BOOLEAN NOT NULL DEFAULT FALSE,
    status          TEXT NOT NULL DEFAULT 'pending',  -- pending | active | paused | banned | deleted
    rules_version   INT,
    token_version   INT NOT NULL DEFAULT 0,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    last_active_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE devices (
    device_id   TEXT NOT NULL,
    user_id     UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (device_id, user_id)
);

CREATE TABLE otp_codes (
    phone_hash    BYTEA PRIMARY KEY,
    code_hash     BYTEA NOT NULL,
    expires_at    TIMESTAMPTZ NOT NULL,
    attempts      INT NOT NULL DEFAULT 0,
    sent_count    INT NOT NULL DEFAULT 1,
    window_start  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE bans (
    id          UUID PRIMARY KEY,
    phone_hash  BYTEA,
    device_id   TEXT,
    user_id     UUID,
    reason      TEXT NOT NULL,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    expires_at  TIMESTAMPTZ,
    created_by  TEXT NOT NULL DEFAULT 'system'
);
CREATE INDEX bans_phone ON bans(phone_hash);
CREATE INDEX bans_device ON bans(device_id);

CREATE TABLE blocks (
    blocker     UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    blocked     UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (blocker, blocked)
);

-- Who matched with whom: kept 90 days for abuse reports and lawful requests.
CREATE TABLE match_log (
    room_id     TEXT PRIMARY KEY,
    user_a      UUID NOT NULL,
    user_b      UUID NOT NULL,
    mode        TEXT NOT NULL,
    started_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    ended_at    TIMESTAMPTZ,
    ended_by    UUID,
    end_reason  TEXT
);
CREATE INDEX match_log_started ON match_log(started_at);

CREATE TABLE reports (
    id            UUID PRIMARY KEY,
    room_id       TEXT,
    reporter      UUID NOT NULL,
    reported      UUID NOT NULL,
    reason        TEXT NOT NULL,
    details       TEXT,
    messages      JSONB,               -- last messages attached by the reporter's phone, if enabled
    status        TEXT NOT NULL DEFAULT 'open',  -- open | actioned | dismissed
    created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
    due_at        TIMESTAMPTZ NOT NULL,
    resolved_at   TIMESTAMPTZ,
    resolution    TEXT,
    resolved_by   TEXT
);
CREATE INDEX reports_open ON reports(status, due_at);

CREATE TABLE feature_flags (
    key              TEXT PRIMARY KEY,
    description      TEXT NOT NULL DEFAULT '',
    enabled          BOOLEAN NOT NULL DEFAULT FALSE,
    tier             TEXT NOT NULL DEFAULT 'free',   -- free | plus | coins | internal
    rollout_percent  INT NOT NULL DEFAULT 100,
    regions          TEXT[] NOT NULL DEFAULT '{}',   -- empty = everywhere
    allow_users      UUID[] NOT NULL DEFAULT '{}',   -- always on for these test users
    requires_verified BOOLEAN NOT NULL DEFAULT FALSE,
    min_karma        INT NOT NULL DEFAULT 0,
    config           JSONB NOT NULL DEFAULT '{}',
    phase            INT NOT NULL DEFAULT 1,
    updated_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE daily_usage (
    user_id         UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    day             DATE NOT NULL,
    skips           INT NOT NULL DEFAULT 0,
    rewarded_skips  INT NOT NULL DEFAULT 0,
    PRIMARY KEY (user_id, day)
);

CREATE TABLE grievances (
    id               UUID PRIMARY KEY,
    user_id          UUID,
    contact          TEXT NOT NULL,
    category         TEXT NOT NULL DEFAULT 'other',
    message          TEXT NOT NULL,
    status           TEXT NOT NULL DEFAULT 'open',  -- open | acknowledged | resolved
    created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    acknowledged_at  TIMESTAMPTZ,
    resolved_at      TIMESTAMPTZ,
    resolution       TEXT
);

-- Seed every flag from the plan. Phase 1 items are on; the rest start off.
INSERT INTO feature_flags (key, description, enabled, tier, phase, requires_verified, min_karma, config) VALUES
 ('admin_dashboard',      'Admin dashboard',                                 TRUE,  'internal', 1, FALSE, 0, '{}'),
 ('banner_ads',           'Banner ads on waiting and between-chat screens', TRUE,  'free',     1, FALSE, 0, '{"hide_on_plus":true}'),
 ('report_attach_messages','Attach the last messages to a report',          TRUE,  'free',     1, FALSE, 0, '{"count":20}'),
 ('interest_matching',    'Interest and language matching',                 FALSE, 'plus',     2, FALSE, 0, '{}'),
 ('region_age_filters',   'Region and age-range filters',                   FALSE, 'plus',     2, FALSE, 0, '{}'),
 ('moods',                'Moods before matching',                          FALSE, 'free',     2, FALSE, 0, '{"moods":["Want to laugh","Talk tech","Need to vent","Practise English","Just bored"]}'),
 ('karma_score',          'Karma score',                                    FALSE, 'free',     2, FALSE, 0, '{}'),
 ('ai_buddy',             'AI chat buddy when nobody is online',            FALSE, 'free',     2, FALSE, 0, '{"after_seconds":20}'),
 ('rewarded_ads',         'Rewarded ads for extra skips',                   FALSE, 'free',     2, FALSE, 0, '{"skips_per_ad":5,"max_per_day":4}'),
 ('plus_subscription',    'Plus subscription',                              FALSE, 'free',     2, FALSE, 0, '{"monthly_inr":99,"yearly_inr":699}'),
 ('add_friend',           'Add friend (both agree)',                        FALSE, 'free',     3, FALSE, 0, '{}'),
 ('icebreakers',          'Icebreakers and mini games',                     FALSE, 'free',     3, FALSE, 0, '{}'),
 ('gifts_coins',          'Virtual gifts and coins',                        FALSE, 'coins',    3, FALSE, 0, '{}'),
 ('verified_badge',       'Verified badge (selfie check)',                  FALSE, 'plus',     3, FALSE, 0, '{}'),
 ('themes_skins',         'Profile themes and chat skins',                  FALSE, 'coins',    3, FALSE, 0, '{}'),
 ('daily_streaks',        'Daily streaks and rewards',                      FALSE, 'free',     3, FALSE, 0, '{"coins_per_day":10}'),
 ('voice_chat',           'Voice chat (daily limit on free)',               FALSE, 'free',     4, TRUE,  70, '{"free_per_day":3}'),
 ('voice_filters',        'Voice filters',                                  FALSE, 'coins',    4, TRUE,  70, '{}'),
 ('reconnect',            'Reconnect with a skipped match (both agree)',    FALSE, 'coins',    4, FALSE, 0, '{"cost_coins":20}'),
 ('timed_events',         'Timed theme events',                             FALSE, 'free',     4, FALSE, 0, '{}'),
 ('boost',                'Boost to be matched first',                      FALSE, 'coins',    4, FALSE, 0, '{"cost_coins":50,"minutes":30}'),
 ('group_rooms',          'Group rooms for 5 to 10 people',                 FALSE, 'free',     5, FALSE, 50, '{"max_size":10}'),
 ('voice_rooms',          'Voice-only hosted rooms',                        FALSE, 'free',     5, TRUE,  70, '{}'),
 ('view_once_photos',     'View-once photos with nudity scan',              FALSE, 'plus',     5, TRUE,  80, '{}'),
 ('live_translation',     'Live translation',                               FALSE, 'plus',     5, FALSE, 0, '{}'),
 ('video_chat',           'Video chat',                                     FALSE, 'free',     5, TRUE,  80, '{"free_per_day":1}'),
 ('creator_rooms',        'Creator rooms with tips',                        FALSE, 'coins',    6, TRUE,  80, '{}'),
 ('watch_together',       'Watch together',                                 FALSE, 'plus',     6, FALSE, 0, '{}');
