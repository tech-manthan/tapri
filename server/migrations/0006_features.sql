-- Everything after the security reviews: games, store items, events,
-- reconnect, karma, verification, rooms, tips and view-once photos.
-- Every new feature starts switched off. No chat or game text is stored.

-- Games: one flag each, under the "icebreakers" umbrella. Coin games are
-- replayed by the server before anyone is paid.
INSERT INTO feature_flags (key, description, enabled, tier, phase, requires_verified, min_karma, config) VALUES
 ('game_rewards',         'Coins for winning games (server replays them)',  FALSE, 'coins', 3, FALSE, 0,
     '{"win_coins":2,"max_per_day":10,"per_pair_per_day":2,"min_seconds":20,"min_moves":5}'),
 ('game_tictactoe',       'Game: tic-tac-toe',        FALSE, 'free', 3, FALSE, 0, '{}'),
 ('game_four_in_row',     'Game: four in a row',      FALSE, 'free', 3, FALSE, 0, '{}'),
 ('game_five_in_row',     'Game: five in a row',      FALSE, 'free', 3, FALSE, 0, '{}'),
 ('game_dots_boxes',      'Game: dots and boxes',     FALSE, 'free', 3, FALSE, 0, '{}'),
 ('game_reversi',         'Game: reversi',            FALSE, 'free', 3, FALSE, 0, '{}'),
 ('game_checkers',        'Game: checkers',           FALSE, 'free', 3, FALSE, 0, '{}'),
 ('game_chess',           'Game: chess',              FALSE, 'free', 3, FALSE, 0, '{}'),
 ('game_pallanguzhi',     'Game: pallanguzhi',        FALSE, 'free', 3, FALSE, 0, '{}'),
 ('game_rps',             'Game: rock paper scissors',FALSE, 'free', 3, FALSE, 0, '{}'),
 ('game_hand_cricket',    'Game: hand cricket',       FALSE, 'free', 3, FALSE, 0, '{}'),
 ('game_ludo',            'Game: ludo',               FALSE, 'free', 3, FALSE, 0, '{}'),
 ('game_snakes_ladders',  'Game: snakes and ladders', FALSE, 'free', 3, FALSE, 0, '{}'),
 ('game_carrom',          'Game: carrom flick',       FALSE, 'free', 3, FALSE, 0, '{}'),
 ('game_memory',          'Game: memory match',       FALSE, 'free', 3, FALSE, 0, '{}'),
 ('game_fleet',           'Game: hidden fleet',       FALSE, 'free', 3, FALSE, 0, '{}'),
 ('game_number_guess',    'Game: guess the number',   FALSE, 'free', 3, FALSE, 0, '{}'),
 ('game_hangman',         'Game: hangman',            FALSE, 'free', 3, FALSE, 0, '{}'),
 ('game_atlas',           'Game: atlas',              FALSE, 'free', 3, FALSE, 0, '{}'),
 ('game_antakshari',      'Game: antakshari',         FALSE, 'free', 3, FALSE, 0, '{}'),
 ('game_twenty_q',        'Game: 20 questions',       FALSE, 'free', 3, FALSE, 0, '{}'),
 ('game_emoji_movie',     'Game: emoji movie',        FALSE, 'free', 3, FALSE, 0, '{}'),
 ('game_draw_guess',      'Game: draw and guess',     FALSE, 'free', 3, FALSE, 0, '{}'),
 ('game_quiz',            'Game: quick quiz',         FALSE, 'free', 3, FALSE, 0, '{}'),
 ('game_would_you_rather','Game: would you rather',   FALSE, 'free', 3, FALSE, 0, '{}'),
 ('game_two_truths',      'Game: two truths and a lie', FALSE, 'free', 3, FALSE, 0, '{}');

-- Settings for features whose flags already existed.
UPDATE feature_flags SET config = '{"max_per_day":5,"window_minutes":10,"cost_coins":20}' WHERE key = 'reconnect';
UPDATE feature_flags SET config = '{"max_size":10}' WHERE key = 'group_rooms';
UPDATE feature_flags SET config = '{"max_size":50,"max_speakers":8}' WHERE key = 'voice_rooms';
UPDATE feature_flags SET config = '{"max_size":200,"platform_cut_percent":30,"min_tip":5,"max_tip":500}' WHERE key = 'creator_rooms';
UPDATE feature_flags SET config = '{"per_day":10,"seconds":10}' WHERE key = 'view_once_photos';
UPDATE feature_flags SET config = '{"chats_for_point":1,"min_chat_seconds":120,"max_per_day":5}' WHERE key = 'karma_score';
UPDATE feature_flags SET config = '{"monthly_inr":99,"yearly_inr":699}' WHERE key = 'plus_subscription';

CREATE TABLE game_rewards (
    gid         TEXT PRIMARY KEY,
    room_id     TEXT NOT NULL,
    game        TEXT NOT NULL,
    winner      UUID NOT NULL,
    loser       UUID NOT NULL,
    coins       INT NOT NULL,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX game_rewards_winner ON game_rewards(winner, created_at);

-- Store: chat skins, profile themes and voice filters, bought with coins.
CREATE TABLE store_items (
    key     TEXT PRIMARY KEY,
    kind    TEXT NOT NULL CHECK (kind IN ('skin', 'theme', 'voice_filter')),
    name    TEXT NOT NULL,
    cost    INT NOT NULL CHECK (cost >= 0),
    data    JSONB NOT NULL DEFAULT '{}',
    sort    INT NOT NULL DEFAULT 0
);
INSERT INTO store_items (key, kind, name, cost, data, sort) VALUES
 ('skin_classic',  'skin',  'Classic',      0,  '{"mine":"#5B3DF5","theirs":"#F4F1FF","ink":"#FFFFFF"}', 0),
 ('skin_masala',   'skin',  'Masala chai',  30, '{"mine":"#B5651D","theirs":"#FFF3E0","ink":"#FFFFFF"}', 1),
 ('skin_monsoon',  'skin',  'Monsoon',      30, '{"mine":"#1F7A8C","theirs":"#E1F2F4","ink":"#FFFFFF"}', 2),
 ('skin_mehendi',  'skin',  'Mehendi',      40, '{"mine":"#4F7942","theirs":"#EEF5E9","ink":"#FFFFFF"}', 3),
 ('skin_diwali',   'skin',  'Diwali night', 50, '{"mine":"#E0A100","theirs":"#2B1B4A","ink":"#1A1200","theirs_ink":"#FFFFFF"}', 4),
 ('skin_kulfi',    'skin',  'Kulfi',        40, '{"mine":"#D46A92","theirs":"#FDEEF4","ink":"#FFFFFF"}', 5),
 ('theme_none',    'theme', 'Plain',        0,  '{"card":"#F4F1FF"}', 0),
 ('theme_sunrise', 'theme', 'Sunrise',      40, '{"card":"#FFB26B","accent":"#FF7B54"}', 1),
 ('theme_ocean',   'theme', 'Ocean',        40, '{"card":"#7AD7F0","accent":"#2A9DFF"}', 2),
 ('theme_cricket', 'theme', 'Cricket green',40, '{"card":"#8BC34A","accent":"#33691E"}', 3),
 ('voice_robot',   'voice_filter', 'Robot',    60, '{"effect":"robot"}', 0),
 ('voice_chipmunk','voice_filter', 'Chipmunk', 60, '{"effect":"high"}', 1),
 ('voice_deep',    'voice_filter', 'Deep',     60, '{"effect":"low"}', 2),
 ('voice_echo',    'voice_filter', 'Echo hall',60, '{"effect":"echo"}', 3);

CREATE TABLE user_items (
    user_id     UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    item_key    TEXT NOT NULL REFERENCES store_items(key),
    bought_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, item_key)
);
ALTER TABLE users ADD COLUMN chat_skin TEXT;
ALTER TABLE users ADD COLUMN profile_theme TEXT;

-- Timed theme events, set up by the admin.
CREATE TABLE events (
    id          UUID PRIMARY KEY,
    title       TEXT NOT NULL,
    blurb       TEXT NOT NULL DEFAULT '',
    emoji       TEXT NOT NULL DEFAULT '🎉',
    interest    TEXT,
    starts_at   TIMESTAMPTZ NOT NULL,
    ends_at     TIMESTAMPTZ NOT NULL,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (ends_at > starts_at)
);
CREATE INDEX events_ends ON events(ends_at);

-- Reconnect: both people must ask, within a few minutes of the chat ending.
CREATE TABLE reconnect_requests (
    room_id     TEXT NOT NULL,
    from_user   UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    to_user     UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (room_id, from_user)
);
ALTER TABLE match_log ADD COLUMN reconnect_of TEXT;

-- Karma earned for good chats, capped per day.
ALTER TABLE daily_usage ADD COLUMN karma_gained INT NOT NULL DEFAULT 0;

-- Verified badge: a selfie doing a random gesture, checked by a moderator.
-- The photo is stored encrypted and deleted as soon as it's decided, and
-- after 7 days if nobody has.
CREATE TABLE verification_requests (
    id          UUID PRIMARY KEY,
    user_id     UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    gesture     TEXT NOT NULL,
    photo       BYTEA,
    status      TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('started', 'pending', 'approved', 'rejected')),
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    decided_at  TIMESTAMPTZ
);
CREATE INDEX verification_status ON verification_requests(status, created_at);
CREATE UNIQUE INDEX verification_one_open ON verification_requests(user_id) WHERE status IN ('started', 'pending');

-- Group, voice and creator rooms: who was in which room and when, for
-- safety. Never what was said.
CREATE TABLE room_log (
    room_id     TEXT PRIMARY KEY,
    kind        TEXT NOT NULL CHECK (kind IN ('group', 'voice', 'creator')),
    host        UUID NOT NULL,
    topic       TEXT NOT NULL,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    ended_at    TIMESTAMPTZ
);
CREATE TABLE room_members (
    room_id     TEXT NOT NULL REFERENCES room_log(room_id) ON DELETE CASCADE,
    user_id     UUID NOT NULL,
    joined_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    left_at     TIMESTAMPTZ,
    PRIMARY KEY (room_id, user_id, joined_at)
);
CREATE INDEX room_members_user ON room_members(user_id, joined_at);

-- Tips to creators. Creators earn coins that can only be spent in the app
-- until a payout provider is set up.
CREATE TABLE tips (
    id              UUID PRIMARY KEY,
    room_id         TEXT NOT NULL,
    from_user       UUID NOT NULL,
    to_user         UUID NOT NULL,
    coins           INT NOT NULL CHECK (coins > 0),
    creator_coins   INT NOT NULL,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX tips_to ON tips(to_user, created_at);
ALTER TABLE users ADD COLUMN creator_earnings INT NOT NULL DEFAULT 0;

-- View-once photos: only that one was sent, for daily limits. The photo
-- itself never reaches the server.
CREATE TABLE photo_log (
    id          UUID PRIMARY KEY,
    room_id     TEXT NOT NULL,
    from_user   UUID NOT NULL,
    to_user     UUID NOT NULL,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX photo_log_from ON photo_log(from_user, created_at);
