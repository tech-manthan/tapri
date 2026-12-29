//! Tests for the features built after the security reviews: games, the
//! store, events, reconnect, karma, verification, rooms, tips and photos.
//! Each feature is off by default; tests switch on what they need.

#![allow(dead_code)]
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::Arc;

use axum::body::Body;
use axum::http::{Request, StatusCode};
use axum::Router;
use http_body_util::BodyExt;
use serde_json::{json, Value};
use sqlx::PgPool;
use tapri_server::billing::DevVerifier;
use tapri_server::buddy::ScriptedBuddy;
use tapri_server::config::Config;
use tapri_server::livekit::FakeRoomService;
use tapri_server::otp::DevOtpSender;
use tapri_server::ssv::StaticSsvKeys;
use tapri_server::state::AppState;
use tower::ServiceExt;

const ADMIN: &str = "test-admin-token";
static NEXT_IP: AtomicU32 = AtomicU32::new(1);

struct T {
    app: Router,
    rooms: Arc<FakeRoomService>,
    db: PgPool,
    state: AppState,
}

fn build(db: PgPool, tweak: impl FnOnce(&mut Config), ssv: Option<StaticSsvKeys>) -> T {
    let mut cfg = Config::for_tests("unused");
    tweak(&mut cfg);
    let rooms = Arc::new(FakeRoomService::default());
    let mut state = AppState::new(
        db.clone(),
        cfg,
        Arc::new(DevOtpSender { code: "123456".into() }),
        rooms.clone(),
        Arc::new(ScriptedBuddy),
        Arc::new(DevVerifier { allow: true }),
    );
    if let Some(k) = ssv {
        state.ssv = Arc::new(k);
    }
    T { app: tapri_server::build_app(state.clone()), rooms, db, state }
}

fn fresh_ip() -> String {
    let n = NEXT_IP.fetch_add(1, Ordering::Relaxed);
    format!("10.{}.{}.{}", (n >> 16) & 255, (n >> 8) & 255, n & 255)
}

/// A request from `ip` (as our proxy would report it).
async fn call_ip(app: &Router, ip: &str, method: &str, path: &str, token: Option<&str>, body: Option<Value>) -> (StatusCode, Value) {
    let mut req = Request::builder().method(method).uri(path).header("x-forwarded-for", ip);
    if let Some(t) = token {
        req = req.header("authorization", format!("Bearer {t}"));
    }
    let req = match body {
        Some(b) => req.header("content-type", "application/json").body(Body::from(b.to_string())).unwrap(),
        None => req.body(Body::empty()).unwrap(),
    };
    let res = app.clone().oneshot(req).await.unwrap();
    let status = res.status();
    let bytes = res.into_body().collect().await.unwrap().to_bytes();
    let v = serde_json::from_slice(&bytes).unwrap_or_else(|_| Value::String(String::from_utf8_lossy(&bytes).into()));
    (status, v)
}

/// A request from a new address each time, so per-address limits stay out of the way.
async fn call(app: &Router, method: &str, path: &str, token: Option<&str>, body: Option<Value>) -> (StatusCode, Value) {
    call_ip(app, &fresh_ip(), method, path, token, body).await
}

async fn otp(app: &Router, phone: &str) -> (StatusCode, Value) {
    call(app, "POST", "/v1/auth/otp", None, Some(json!({ "phone": phone }))).await
}

async fn verify(app: &Router, phone: &str, code: &str) -> (StatusCode, Value) {
    call(app, "POST", "/v1/auth/verify", None, Some(json!({ "phone": phone, "code": code, "device_id": format!("dev-{phone}") }))).await
}

async fn adult(app: &Router, phone: &str, nick: &str) -> (String, String) {
    assert_eq!(otp(app, phone).await.0, StatusCode::OK);
    let (s, v) = verify(app, phone, "123456").await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let token = v["token"].as_str().unwrap().to_string();
    let (s, v) = call(
        app,
        "PUT",
        "/v1/me/profile",
        Some(&token),
        Some(json!({
            "nickname": nick, "avatar": "chai", "date_of_birth": "1998-04-12",
            "interests": ["Cricket", "Music", "Movies"], "languages": ["Hindi"], "accept_rules_version": 1
        })),
    )
    .await;
    assert_eq!(s, StatusCode::OK, "{v}");
    (token, v["id"].as_str().unwrap().to_string())
}

async fn pair(app: &Router, a: &str, b: &str) -> String {
    let (_, w) = call(app, "POST", "/v1/match/join", Some(a), Some(json!({ "mode": "text" }))).await;
    assert_eq!(w["status"], "waiting", "{w}");
    let (_, m) = call(app, "POST", "/v1/match/join", Some(b), Some(json!({ "mode": "text" }))).await;
    assert_eq!(m["status"], "matched", "{m}");
    call(app, "GET", "/v1/match/poll", Some(a), None).await;
    m["room_id"].as_str().unwrap().to_string()
}


async fn flag(t: &T, key: &str, body: Value) {
    let (s, v) = call(&t.app, "PATCH", &format!("/v1/admin/flags/{key}"), Some(ADMIN), Some(body)).await;
    assert_eq!(s, StatusCode::OK, "{key}: {v}");
}

async fn on(t: &T, keys: &[&str]) {
    for k in keys {
        flag(t, k, json!({ "enabled": true })).await;
    }
}

async fn give_coins(t: &T, user: &str, coins: i32) {
    sqlx::query("UPDATE users SET coins = $2 WHERE id = $1::uuid").bind(user).bind(coins).execute(&t.db).await.unwrap();
}

/// Coins as if bought in the Play store, so they can be tipped too.
async fn give_bought_coins(t: &T, user: &str, coins: i32) {
    sqlx::query("UPDATE users SET coins = $2, tippable_coins = $2 WHERE id = $1::uuid").bind(user).bind(coins).execute(&t.db).await.unwrap();
}

async fn coins(t: &T, user: &str) -> i32 {
    let (c,): (i32,) = sqlx::query_as("SELECT coins FROM users WHERE id = $1::uuid").bind(user).fetch_one(&t.db).await.unwrap();
    c
}

/// Makes a chat look older than it is.
async fn age_room(t: &T, room: &str, secs: i64) {
    sqlx::query("UPDATE match_log SET started_at = now() - make_interval(secs => $2) WHERE room_id = $1")
        .bind(room)
        .bind(secs as f64)
        .execute(&t.db)
        .await
        .unwrap();
}

// ---- Games ----

fn ttt_win() -> Value {
    json!([
        {"seat": 0, "mv": {"c": 0}}, {"seat": 1, "mv": {"c": 3}}, {"seat": 0, "mv": {"c": 1}},
        {"seat": 1, "mv": {"c": 4}}, {"seat": 0, "mv": {"c": 2}}
    ])
}

async fn rated_setup(t: &T) -> (String, String, String, String, String) {
    on(t, &["icebreakers", "game_tictactoe", "game_rewards"]).await;
    flag(t, "game_rewards", json!({ "config": {"win_coins": 3, "max_per_day": 10, "per_pair_per_day": 2, "min_seconds": 0, "min_moves": 5} })).await;
    let (a, aid) = adult(&t.app, "9300000001", "Asha").await;
    let (b, bid) = adult(&t.app, "9300000002", "Bilal").await;
    let room = pair(&t.app, &a, &b).await;
    (a, aid, b, bid, room)
}

async fn report(t: &T, token: &str, gid: &str, seat: usize, moves: &Value) -> Value {
    let (s, v) = call(&t.app, "POST", &format!("/v1/games/{gid}/result"), Some(token), Some(json!({ "seat": seat, "moves": moves }))).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    v
}

#[sqlx::test(migrations = "./migrations")]
async fn a_checked_win_pays_the_winner_once(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, aid, b, bid, room) = rated_setup(&t).await;
    let gid = "00112233445566778899aabb";
    for tok in [&a, &b] {
        let (s, v) = call(&t.app, "POST", "/v1/games", Some(tok), Some(json!({ "room_id": room, "gid": gid, "game": "tictactoe" }))).await;
        assert_eq!(s, StatusCode::OK, "{v}");
    }
    // The host (seat 0) won. Whoever reports first waits for the other.
    assert_eq!(report(&t, &b, gid, 1, &ttt_win()).await["status"], "waiting");
    let v = report(&t, &a, gid, 0, &ttt_win()).await;
    assert_eq!(v["coins_won"], 3, "{v}");
    assert_eq!(coins(&t, &aid).await, 3);
    assert_eq!(coins(&t, &bid).await, 0);
    // Reporting again pays nothing more.
    assert_eq!(report(&t, &a, gid, 0, &ttt_win()).await["coins_won"], 0);
    assert_eq!(coins(&t, &aid).await, 3);
}

#[sqlx::test(migrations = "./migrations")]
async fn a_made_up_or_disputed_game_pays_nothing(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, aid, b, bid, room) = rated_setup(&t).await;
    // 1. The two phones disagree: b says b won.
    let g1 = "aaaaaaaaaaaaaaaa0001";
    for tok in [&a, &b] {
        call(&t.app, "POST", "/v1/games", Some(tok), Some(json!({ "room_id": room, "gid": g1, "game": "tictactoe" }))).await;
    }
    let b_wins = json!([
        {"seat": 0, "mv": {"c": 0}}, {"seat": 1, "mv": {"c": 3}}, {"seat": 0, "mv": {"c": 1}},
        {"seat": 1, "mv": {"c": 4}}, {"seat": 0, "mv": {"c": 8}}, {"seat": 1, "mv": {"c": 5}}
    ]);
    report(&t, &a, g1, 0, &ttt_win()).await;
    assert_eq!(report(&t, &b, g1, 1, &b_wins).await["coins_won"], 0);
    // 2. Both send the same list, but it breaks the rules (a moves twice).
    let g2 = "aaaaaaaaaaaaaaaa0002";
    call(&t.app, "POST", "/v1/games", Some(&a), Some(json!({ "room_id": room, "gid": g2, "game": "tictactoe" }))).await;
    let cheat = json!([
        {"seat": 0, "mv": {"c": 0}}, {"seat": 0, "mv": {"c": 1}}, {"seat": 0, "mv": {"c": 2}},
        {"seat": 1, "mv": {"c": 3}}, {"seat": 1, "mv": {"c": 4}}
    ]);
    report(&t, &a, g2, 0, &cheat).await;
    assert_eq!(report(&t, &b, g2, 1, &cheat).await["coins_won"], 0);
    // 3. Both claim seat 0.
    let g3 = "aaaaaaaaaaaaaaaa0003";
    call(&t.app, "POST", "/v1/games", Some(&a), Some(json!({ "room_id": room, "gid": g3, "game": "tictactoe" }))).await;
    report(&t, &a, g3, 0, &ttt_win()).await;
    assert_eq!(report(&t, &b, g3, 0, &ttt_win()).await["coins_won"], 0);
    // 4. An unfinished game.
    let g4 = "aaaaaaaaaaaaaaaa0004";
    call(&t.app, "POST", "/v1/games", Some(&a), Some(json!({ "room_id": room, "gid": g4, "game": "tictactoe" }))).await;
    let short = json!([{"seat": 0, "mv": {"c": 0}}, {"seat": 1, "mv": {"c": 3}}]);
    report(&t, &a, g4, 0, &short).await;
    report(&t, &b, g4, 1, &short).await;
    assert_eq!(coins(&t, &aid).await + coins(&t, &bid).await, 0);
}

#[sqlx::test(migrations = "./migrations")]
async fn outsiders_and_other_rooms_cant_touch_a_game(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, _aid, _b, _bid, room) = rated_setup(&t).await;
    let (c, _) = adult(&t.app, "9300000003", "Chitra").await;
    // c isn't in the room.
    let (s, _) = call(&t.app, "POST", "/v1/games", Some(&c), Some(json!({ "room_id": room, "gid": "bbbbbbbbbbbbbbbb", "game": "tictactoe" }))).await;
    assert_eq!(s, StatusCode::NOT_FOUND);
    call(&t.app, "POST", "/v1/games", Some(&a), Some(json!({ "room_id": room, "gid": "cccccccccccccccc", "game": "tictactoe" }))).await;
    let (s, _) = call(&t.app, "POST", "/v1/games/cccccccccccccccc/result", Some(&c), Some(json!({ "seat": 1, "moves": ttt_win() }))).await;
    assert_eq!(s, StatusCode::NOT_FOUND);
    // Not a coin game, a bad id, or a game whose flag is off.
    for (gid, game) in [("dddddddddddddddd", "ludo"), ("NOT-HEX-AT-ALL!!", "tictactoe")] {
        let (s, _) = call(&t.app, "POST", "/v1/games", Some(&a), Some(json!({ "room_id": room, "gid": gid, "game": game }))).await;
        assert_eq!(s, StatusCode::BAD_REQUEST);
    }
    let (s, _) = call(&t.app, "POST", "/v1/games", Some(&a), Some(json!({ "room_id": room, "gid": "eeeeeeeeeeeeeeee", "game": "chess" }))).await;
    assert_eq!(s, StatusCode::FORBIDDEN);
}

#[sqlx::test(migrations = "./migrations")]
async fn farming_coins_between_two_accounts_hits_the_pair_cap(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, aid, b, bid, room) = rated_setup(&t).await;
    for i in 0..4 {
        let gid = format!("ffffffffffffff{i:02}");
        call(&t.app, "POST", "/v1/games", Some(&a), Some(json!({ "room_id": room, "gid": gid, "game": "tictactoe" }))).await;
        // They take turns "winning".
        let (wseat, w, l) = if i % 2 == 0 { (0, &a, &b) } else { (0, &b, &a) };
        report(&t, w, &gid, wseat, &ttt_win()).await;
        report(&t, l, &gid, 1, &ttt_win()).await;
    }
    // per_pair_per_day is 2, counting both directions.
    assert_eq!(coins(&t, &aid).await + coins(&t, &bid).await, 6);
}

#[sqlx::test(migrations = "./migrations")]
async fn two_accounts_on_one_phone_earn_nothing_from_each_other(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, aid, b, bid, room) = rated_setup(&t).await;
    sqlx::query("INSERT INTO devices (device_id, user_id) SELECT 'shared-phone', id FROM users WHERE id IN ($1::uuid, $2::uuid) ON CONFLICT DO NOTHING")
        .bind(&aid)
        .bind(&bid)
        .execute(&t.db)
        .await
        .unwrap();
    let gid = "1234567890abcdef";
    call(&t.app, "POST", "/v1/games", Some(&a), Some(json!({ "room_id": room, "gid": gid, "game": "tictactoe" }))).await;
    report(&t, &a, gid, 0, &ttt_win()).await;
    assert_eq!(report(&t, &b, gid, 1, &ttt_win()).await["coins_won"], 0);
    assert_eq!(coins(&t, &aid).await, 0);
}

// ---- Icebreakers and the store ----

#[sqlx::test(migrations = "./migrations")]
async fn icebreakers_come_as_a_numbered_list(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, _) = adult(&t.app, "9300000101", "Asha").await;
    assert_eq!(call(&t.app, "GET", "/v1/icebreakers", Some(&a), None).await.0, StatusCode::FORBIDDEN);
    on(&t, &["icebreakers"]).await;
    let (s, v) = call(&t.app, "GET", "/v1/icebreakers", Some(&a), None).await;
    assert_eq!(s, StatusCode::OK);
    assert!(v["icebreakers"].as_array().unwrap().len() >= 15);
    assert_eq!(v["icebreakers"][0]["id"], 0);
}

#[sqlx::test(migrations = "./migrations")]
async fn store_items_cost_coins_once_and_only_owned_ones_can_be_worn(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, aid) = adult(&t.app, "9300000201", "Asha").await;
    let (b, _) = adult(&t.app, "9300000202", "Bilal").await;
    assert_eq!(call(&t.app, "GET", "/v1/store", Some(&a), None).await.0, StatusCode::FORBIDDEN);
    on(&t, &["themes_skins"]).await;
    give_coins(&t, &aid, 100).await;
    let (_, v) = call(&t.app, "GET", "/v1/store", Some(&a), None).await;
    assert!(v["items"].as_array().unwrap().iter().all(|i| i["kind"] != "voice_filter"), "voice filters have their own flag");
    // Wearing something not bought.
    let (s, _) = call(&t.app, "PUT", "/v1/store/active", Some(&a), Some(json!({ "chat_skin": "skin_masala" }))).await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    // Ten buys at once pay once.
    let buys = (0..10).map(|_| {
        let app = t.app.clone();
        let a = a.clone();
        async move { call(&app, "POST", "/v1/store/buy", Some(&a), Some(json!({ "key": "skin_masala" }))).await }
    });
    let results = futures::future::join_all(buys).await;
    assert_eq!(results.iter().filter(|(s, _)| *s == StatusCode::OK).count(), 1, "{results:?}");
    assert_eq!(coins(&t, &aid).await, 70);
    // A skin can't be worn as a theme, and a voice filter can't be bought while off.
    let (s, _) = call(&t.app, "PUT", "/v1/store/active", Some(&a), Some(json!({ "profile_theme": "skin_masala" }))).await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    let (s, _) = call(&t.app, "POST", "/v1/store/buy", Some(&a), Some(json!({ "key": "voice_robot" }))).await;
    assert_eq!(s, StatusCode::FORBIDDEN);
    let (s, _) = call(&t.app, "PUT", "/v1/store/active", Some(&a), Some(json!({ "chat_skin": "skin_masala", "profile_theme": "theme_none" }))).await;
    assert_eq!(s, StatusCode::OK);
    // The other person sees it with the match.
    let (_, w) = call(&t.app, "POST", "/v1/match/join", Some(&a), Some(json!({ "mode": "text" }))).await;
    assert_eq!(w["status"], "waiting");
    let (_, m) = call(&t.app, "POST", "/v1/match/join", Some(&b), Some(json!({ "mode": "text" }))).await;
    assert_eq!(m["peer"]["skin"], "skin_masala", "{m}");
    // Not enough coins.
    give_coins(&t, &aid, 10).await;
    let (_, v) = call(&t.app, "POST", "/v1/store/buy", Some(&a), Some(json!({ "key": "skin_diwali" }))).await;
    assert_eq!(v["error"], "not_enough_coins");
    let owned: (i64,) = sqlx::query_as("SELECT count(*) FROM user_items WHERE item_key = 'skin_diwali'").fetch_one(&t.db).await.unwrap();
    assert_eq!(owned.0, 0, "a failed buy leaves nothing owned");
}

// ---- Timed events ----

#[sqlx::test(migrations = "./migrations")]
async fn events_match_only_people_in_the_same_event(db: PgPool) {
    let t = build(db, |_| {}, None);
    on(&t, &["timed_events"]).await;
    let now = chrono::Utc::now();
    let (s, v) = call(&t.app, "POST", "/v1/admin/events", Some(ADMIN), Some(json!({
        "title": "Cricket night", "emoji": "🏏", "starts_at": now - chrono::Duration::minutes(5), "ends_at": now + chrono::Duration::hours(2)
    }))).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let event = v["id"].as_str().unwrap().to_string();
    let (s, _) = call(&t.app, "POST", "/v1/admin/events", Some(ADMIN), Some(json!({
        "title": "Too long", "starts_at": now, "ends_at": now + chrono::Duration::days(30)
    }))).await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    // The dashboard lists events, and only with the admin token.
    let (_, v) = call(&t.app, "GET", "/v1/admin/events", Some(ADMIN), None).await;
    assert_eq!(v["events"][0]["title"], "Cricket night");
    assert_eq!(call(&t.app, "GET", "/v1/admin/events", None, None).await.0, StatusCode::UNAUTHORIZED);
    let (a, _) = adult(&t.app, "9300000301", "Asha").await;
    let (b, _) = adult(&t.app, "9300000302", "Bilal").await;
    let (c, _) = adult(&t.app, "9300000303", "Chitra").await;
    let (_, v) = call(&t.app, "GET", "/v1/events", Some(&a), None).await;
    assert_eq!(v["events"][0]["live"], true);
    let (_, w) = call(&t.app, "POST", "/v1/match/join", Some(&a), Some(json!({ "mode": "text", "event": event }))).await;
    assert_eq!(w["status"], "waiting");
    // Someone outside the event isn't matched with a.
    let (_, w) = call(&t.app, "POST", "/v1/match/join", Some(&b), Some(json!({ "mode": "text" }))).await;
    assert_eq!(w["status"], "waiting");
    let (_, m) = call(&t.app, "POST", "/v1/match/join", Some(&c), Some(json!({ "mode": "text", "event": event }))).await;
    assert_eq!(m["status"], "matched", "{m}");
    // A made-up or finished event is refused.
    let (s, _) = call(&t.app, "POST", "/v1/match/join", Some(&b), Some(json!({ "mode": "text", "event": uuid::Uuid::new_v4() }))).await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    let (a2, _) = adult(&t.app, "9300000304", "Dev").await;
    assert_eq!(call(&t.app, "GET", "/v1/events", Some(&a2), None).await.0, StatusCode::OK);
    let (s, _) = call(&t.app, "GET", "/v1/events", Some(&a2), Some(json!({}))).await;
    assert_eq!(s, StatusCode::OK);
}

// ---- Karma ----

#[sqlx::test(migrations = "./migrations")]
async fn a_good_long_chat_earns_karma_up_to_the_cap(db: PgPool) {
    let t = build(db, |_| {}, None);
    on(&t, &["karma_score"]).await;
    flag(&t, "karma_score", json!({ "config": {"min_chat_seconds": 120, "max_per_day": 2} })).await;
    let (a, aid) = adult(&t.app, "9300000401", "Asha").await;
    let (b, _) = adult(&t.app, "9300000402", "Bilal").await;
    sqlx::query("UPDATE users SET karma = 80").execute(&t.db).await.unwrap();
    let karma = |id: String| {
        let db = t.db.clone();
        async move { sqlx::query_as::<_, (i32,)>("SELECT karma FROM users WHERE id = $1::uuid").bind(id).fetch_one(&db).await.unwrap().0 }
    };
    // A short chat earns nothing.
    let room = pair(&t.app, &a, &b).await;
    call(&t.app, "POST", "/v1/match/leave", Some(&a), Some(json!({ "room_id": room, "reason": "left" }))).await;
    assert_eq!(karma(aid.clone()).await, 80);
    // Long chats with three new people: only two count today.
    for i in 0..3 {
        let (p, _) = adult(&t.app, &format!("930000041{i}"), "Pat").await;
        let room = pair(&t.app, &a, &p).await;
        age_room(&t, &room, 300).await;
        call(&t.app, "POST", "/v1/match/leave", Some(&a), Some(json!({ "room_id": room, "reason": "left" }))).await;
    }
    assert_eq!(karma(aid.clone()).await, 82, "two a day at most");
}

// ---- Reconnect ----

async fn reconnect_setup(t: &T) -> (String, String, String, String, String) {
    on(t, &["reconnect"]).await;
    let (a, aid) = adult(&t.app, "9300000501", "Asha").await;
    let (b, bid) = adult(&t.app, "9300000502", "Bilal").await;
    give_coins(t, &aid, 50).await;
    give_coins(t, &bid, 50).await;
    let room = pair(&t.app, &a, &b).await;
    age_room(t, &room, 60).await;
    call(&t.app, "POST", "/v1/match/leave", Some(&a), Some(json!({ "room_id": room, "reason": "skip" }))).await;
    (a, aid, b, bid, room)
}

#[sqlx::test(migrations = "./migrations")]
async fn reconnecting_needs_both_and_both_pay(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, aid, b, bid, room) = reconnect_setup(&t).await;
    let (_, v) = call(&t.app, "GET", "/v1/reconnect", Some(&b), None).await;
    assert_eq!(v["chats"][0]["room_id"], room.as_str(), "{v}");
    let (_, v) = call(&t.app, "POST", "/v1/reconnect", Some(&a), Some(json!({ "room_id": room }))).await;
    assert_eq!(v["status"], "asked");
    assert_eq!(coins(&t, &aid).await, 50, "nobody pays until both ask");
    let (_, v) = call(&t.app, "POST", "/v1/reconnect", Some(&b), Some(json!({ "room_id": room }))).await;
    assert_eq!(v["status"], "matched", "{v}");
    assert_eq!(coins(&t, &aid).await, 30);
    assert_eq!(coins(&t, &bid).await, 30);
    // a picks up the new chat on the next poll.
    let (_, p) = call(&t.app, "GET", "/v1/match/poll", Some(&a), None).await;
    assert_eq!(p["status"], "matched");
    assert_eq!(p["room_id"], v["room_id"]);
}

#[sqlx::test(migrations = "./migrations")]
async fn no_reconnect_after_a_block_or_report_or_for_outsiders(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, _aid, b, bid, room) = reconnect_setup(&t).await;
    let (c, _) = adult(&t.app, "9300000503", "Chitra").await;
    let (s, _) = call(&t.app, "POST", "/v1/reconnect", Some(&c), Some(json!({ "room_id": room }))).await;
    assert_eq!(s, StatusCode::NOT_FOUND);
    call(&t.app, "POST", "/v1/blocks", Some(&b), Some(json!({ "user_id": _aid }))).await;
    let (s, _) = call(&t.app, "POST", "/v1/reconnect", Some(&a), Some(json!({ "room_id": room }))).await;
    assert_eq!(s, StatusCode::NOT_FOUND);
    let (_, v) = call(&t.app, "GET", "/v1/reconnect", Some(&a), None).await;
    assert!(v["chats"].as_array().unwrap().is_empty());
    let _ = bid;
}

// ---- Verified badge ----

fn tiny_jpeg() -> String {
    let mut b = vec![0xFF, 0xD8, 0xFF, 0xE0];
    b.resize(4096, 7);
    base64::Engine::encode(&base64::engine::general_purpose::STANDARD, b)
}

#[sqlx::test(migrations = "./migrations")]
async fn verification_selfies_are_checked_by_hand_then_deleted(db: PgPool) {
    let t = build(db, |_| {}, None);
    on(&t, &["verified_badge"]).await;
    let (a, aid) = adult(&t.app, "9300000601", "Asha").await;
    // Plus only.
    assert_eq!(call(&t.app, "POST", "/v1/verify", Some(&a), None).await.0, StatusCode::FORBIDDEN);
    sqlx::query("UPDATE users SET tier = 'plus', plus_until = now() + interval '30 days'").execute(&t.db).await.unwrap();
    let (s, v) = call(&t.app, "POST", "/v1/verify", Some(&a), None).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let id = v["id"].as_str().unwrap().to_string();
    assert!(v["gesture"].as_str().unwrap().len() > 5);
    // Not a JPEG.
    let png = base64::Engine::encode(&base64::engine::general_purpose::STANDARD, [0x89, b'P', b'N', b'G'].repeat(512));
    let (s, _) = call(&t.app, "POST", &format!("/v1/verify/{id}/photo"), Some(&a), Some(json!({ "jpeg_base64": png }))).await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    let (s, _) = call(&t.app, "POST", &format!("/v1/verify/{id}/photo"), Some(&a), Some(json!({ "jpeg_base64": tiny_jpeg() }))).await;
    assert_eq!(s, StatusCode::OK);
    // Stored encrypted, not as the raw photo.
    let (photo,): (Option<Vec<u8>>,) = sqlx::query_as("SELECT photo FROM verification_requests WHERE id = $1::uuid").bind(&id).fetch_one(&t.db).await.unwrap();
    assert!(!photo.unwrap().starts_with(&[0xFF, 0xD8]));
    let (_, v) = call(&t.app, "GET", "/v1/admin/verifications", Some(ADMIN), None).await;
    assert_eq!(v["requests"][0]["id"], id.as_str());
    let res = t.app.clone().oneshot(Request::builder().uri(format!("/v1/admin/verifications/{id}/photo")).header("authorization", format!("Bearer {ADMIN}")).header("x-forwarded-for", fresh_ip()).body(Body::empty()).unwrap()).await.unwrap();
    assert_eq!(res.status(), StatusCode::OK);
    assert!(res.into_body().collect().await.unwrap().to_bytes().starts_with(&[0xFF, 0xD8, 0xFF]));
    let (s, _) = call(&t.app, "POST", &format!("/v1/admin/verifications/{id}"), Some(ADMIN), Some(json!({ "approve": true }))).await;
    assert_eq!(s, StatusCode::OK);
    let (v, photo): (bool, Option<Vec<u8>>) = sqlx::query_as("SELECT u.verified, r.photo FROM users u JOIN verification_requests r ON r.user_id = u.id WHERE u.id = $1::uuid")
        .bind(&aid)
        .fetch_one(&t.db)
        .await
        .unwrap();
    assert!(v);
    assert!(photo.is_none(), "the selfie is gone once decided");
    // Users can't see the queue.
    assert_eq!(call(&t.app, "GET", "/v1/admin/verifications", Some(&a), None).await.0, StatusCode::UNAUTHORIZED);
}

// ---- View-once photos ----

#[sqlx::test(migrations = "./migrations")]
async fn photo_tickets_tell_only_the_other_phone_and_follow_the_locks(db: PgPool) {
    let t = build(db, |_| {}, None);
    on(&t, &["view_once_photos"]).await;
    let (a, aid) = adult(&t.app, "9300000701", "Asha").await;
    let (b, bid) = adult(&t.app, "9300000702", "Bilal").await;
    let room = pair(&t.app, &a, &b).await;
    // Plus, verified and karma 80 are all needed.
    let (s, v) = call(&t.app, "POST", "/v1/photos", Some(&a), Some(json!({ "room_id": room }))).await;
    assert_eq!(s, StatusCode::FORBIDDEN, "{v}");
    sqlx::query("UPDATE users SET tier = 'plus', plus_until = now() + interval '30 days', verified = TRUE WHERE id = $1::uuid").bind(&aid).execute(&t.db).await.unwrap();
    let (_, v) = call(&t.app, "POST", "/v1/photos", Some(&a), Some(json!({ "room_id": room }))).await;
    assert_eq!(v["error"], "too_soon", "{v}");
    age_room(&t, &room, 120).await;
    let (s, v) = call(&t.app, "POST", "/v1/photos", Some(&a), Some(json!({ "room_id": room }))).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let sent = t.rooms.sent.lock().unwrap().clone();
    let (r, topic, to, notice) = sent.last().unwrap();
    assert_eq!((r.as_str(), topic.as_str()), (room.as_str(), "srv"));
    assert_eq!(to, &vec![bid.clone()]);
    assert_eq!(notice["pid"], v["pid"]);
    // Someone not in the chat can't get a ticket for it.
    let (c, cid) = adult(&t.app, "9300000703", "Chitra").await;
    sqlx::query("UPDATE users SET tier = 'plus', plus_until = now() + interval '30 days', verified = TRUE WHERE id = $1::uuid").bind(&cid).execute(&t.db).await.unwrap();
    assert_eq!(call(&t.app, "POST", "/v1/photos", Some(&c), Some(json!({ "room_id": room }))).await.0, StatusCode::NOT_FOUND);
}

// ---- Rooms and tips ----

async fn room_people(t: &T) -> (String, String, String, String, String, String) {
    let (a, aid) = adult(&t.app, "9300000801", "Asha").await;
    let (b, bid) = adult(&t.app, "9300000802", "Bilal").await;
    let (c, cid) = adult(&t.app, "9300000803", "Chitra").await;
    (a, aid, b, bid, c, cid)
}

#[sqlx::test(migrations = "./migrations")]
async fn group_rooms_have_listed_topics_and_hosts_can_remove_people(db: PgPool) {
    let t = build(db, |_| {}, None);
    on(&t, &["group_rooms"]).await;
    let (a, _aid, b, bid, c, cid) = room_people(&t).await;
    let (s, _) = call(&t.app, "POST", "/v1/rooms", Some(&a), Some(json!({ "kind": "group", "topic": "Call me on 98xxxxxxx" }))).await;
    assert_eq!(s, StatusCode::BAD_REQUEST, "no free-text room names");
    let (s, v) = call(&t.app, "POST", "/v1/rooms", Some(&a), Some(json!({ "kind": "group", "topic": "Cricket", "language": "Hindi" }))).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v["role"], "host");
    let room = v["room_id"].as_str().unwrap().to_string();
    let (s, _) = call(&t.app, "POST", "/v1/rooms", Some(&a), Some(json!({ "kind": "group", "topic": "Music" }))).await;
    assert_eq!(s, StatusCode::BAD_REQUEST, "one hosted room at a time");
    let (_, v) = call(&t.app, "GET", "/v1/rooms?kind=group", Some(&b), None).await;
    assert_eq!(v["rooms"][0]["room_id"], room.as_str());
    let (s, j) = call(&t.app, "POST", &format!("/v1/rooms/{room}/join"), Some(&b), None).await;
    assert_eq!(s, StatusCode::OK);
    // Group room tokens can't publish audio or video.
    let claims = token_grant(j["token"].as_str().unwrap());
    assert_eq!(claims["video"]["canPublish"], false);
    // c blocked b, so c can't join a room b is in.
    call(&t.app, "POST", "/v1/blocks", Some(&c), Some(json!({ "user_id": bid }))).await;
    assert_eq!(call(&t.app, "POST", &format!("/v1/rooms/{room}/join"), Some(&c), None).await.0, StatusCode::FORBIDDEN);
    // Only the host removes people, and removed people can't come back.
    assert_eq!(call(&t.app, "POST", &format!("/v1/rooms/{room}/remove"), Some(&b), Some(json!({ "user_id": cid }))).await.0, StatusCode::FORBIDDEN);
    let (s, _) = call(&t.app, "POST", &format!("/v1/rooms/{room}/remove"), Some(&a), Some(json!({ "user_id": bid }))).await;
    assert_eq!(s, StatusCode::OK);
    assert!(t.rooms.calls.lock().unwrap().iter().any(|c| c == &format!("remove:{room}:{bid}")));
    assert_eq!(call(&t.app, "POST", &format!("/v1/rooms/{room}/join"), Some(&b), None).await.0, StatusCode::FORBIDDEN);
    // A report from a room needs the two to have shared it.
    let (s, v) = call(&t.app, "POST", "/v1/reports", Some(&a), Some(json!({ "room_id": room, "reported_user_id": bid, "reason": "spam", "also_block": false }))).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let (s, _) = call(&t.app, "POST", "/v1/reports", Some(&c), Some(json!({ "room_id": room, "reported_user_id": bid, "reason": "spam" }))).await;
    assert_eq!(s, StatusCode::NOT_FOUND);
    // The host leaving closes the room.
    let (_, v) = call(&t.app, "POST", &format!("/v1/rooms/{room}/leave"), Some(&a), None).await;
    assert_eq!(v["closed"], true);
    let (_, v) = call(&t.app, "GET", "/v1/rooms?kind=group", Some(&c), None).await;
    assert!(v["rooms"].as_array().unwrap().is_empty());
}

fn token_grant(token: &str) -> Value {
    let part = token.split('.').nth(1).unwrap();
    let bytes = base64::Engine::decode(&base64::engine::general_purpose::URL_SAFE_NO_PAD, part).unwrap();
    serde_json::from_slice(&bytes).unwrap()
}

#[sqlx::test(migrations = "./migrations")]
async fn voice_rooms_need_the_host_to_hand_out_the_mic(db: PgPool) {
    let t = build(db, |_| {}, None);
    on(&t, &["voice_rooms"]).await;
    let (a, aid, b, bid, _c, _) = room_people(&t).await;
    // Voice rooms need a verified host.
    assert_eq!(call(&t.app, "POST", "/v1/rooms", Some(&a), Some(json!({ "kind": "voice", "topic": "Music" }))).await.0, StatusCode::FORBIDDEN);
    sqlx::query("UPDATE users SET verified = TRUE WHERE id IN ($1::uuid, $2::uuid)").bind(&aid).bind(&bid).execute(&t.db).await.unwrap();
    let (_, v) = call(&t.app, "POST", "/v1/rooms", Some(&a), Some(json!({ "kind": "voice", "topic": "Music" }))).await;
    let room = v["room_id"].as_str().unwrap().to_string();
    assert_eq!(token_grant(v["token"].as_str().unwrap())["video"]["canPublishSources"], json!(["microphone"]));
    let (_, j) = call(&t.app, "POST", &format!("/v1/rooms/{room}/join"), Some(&b), None).await;
    assert_eq!(j["role"], "listener");
    assert_eq!(token_grant(j["token"].as_str().unwrap())["video"]["canPublish"], false);
    call(&t.app, "POST", &format!("/v1/rooms/{room}/hand"), Some(&b), None).await;
    let (_, d) = call(&t.app, "GET", &format!("/v1/rooms/{room}"), Some(&a), None).await;
    assert!(d["members"].as_array().unwrap().iter().any(|m| m["hand"] == true));
    assert_eq!(call(&t.app, "POST", &format!("/v1/rooms/{room}/speakers"), Some(&b), Some(json!({ "user_id": bid, "speak": true }))).await.0, StatusCode::FORBIDDEN);
    let (s, _) = call(&t.app, "POST", &format!("/v1/rooms/{room}/speakers"), Some(&a), Some(json!({ "user_id": bid, "speak": true }))).await;
    assert_eq!(s, StatusCode::OK);
    assert!(t.rooms.calls.lock().unwrap().iter().any(|c| c == &format!("speaker:{room}:{bid}:true")));
}

#[sqlx::test(migrations = "./migrations")]
async fn tips_move_coins_to_the_creator_less_the_cut(db: PgPool) {
    let t = build(db, |_| {}, None);
    on(&t, &["creator_rooms"]).await;
    flag(&t, "creator_rooms", json!({ "min_karma": 0, "requires_verified": false })).await;
    let (a, aid, b, bid, c, _) = room_people(&t).await;
    give_bought_coins(&t, &bid, 100).await;
    let (_, v) = call(&t.app, "POST", "/v1/rooms", Some(&a), Some(json!({ "kind": "creator", "topic": "Startups" }))).await;
    let room = v["room_id"].as_str().unwrap().to_string();
    call(&t.app, "POST", &format!("/v1/rooms/{room}/join"), Some(&b), None).await;
    // Not in the room, too small, or to yourself.
    assert_eq!(call(&t.app, "POST", &format!("/v1/rooms/{room}/tips"), Some(&c), Some(json!({ "coins": 10 }))).await.0, StatusCode::NOT_FOUND);
    assert_eq!(call(&t.app, "POST", &format!("/v1/rooms/{room}/tips"), Some(&b), Some(json!({ "coins": 1 }))).await.0, StatusCode::BAD_REQUEST);
    assert_eq!(call(&t.app, "POST", &format!("/v1/rooms/{room}/tips"), Some(&b), Some(json!({ "coins": -50 }))).await.0, StatusCode::BAD_REQUEST);
    assert_eq!(call(&t.app, "POST", &format!("/v1/rooms/{room}/tips"), Some(&a), Some(json!({ "coins": 10 }))).await.0, StatusCode::BAD_REQUEST);
    let (s, v) = call(&t.app, "POST", &format!("/v1/rooms/{room}/tips"), Some(&b), Some(json!({ "coins": 50 }))).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(coins(&t, &bid).await, 50);
    let (earned, spendable): (i32, i32) = sqlx::query_as("SELECT creator_earnings, coins FROM users WHERE id = $1::uuid").bind(&aid).fetch_one(&t.db).await.unwrap();
    assert_eq!((earned, spendable), (35, 0), "70% to the creator, and not as spendable coins");
    // More than they have.
    let (_, v) = call(&t.app, "POST", &format!("/v1/rooms/{room}/tips"), Some(&b), Some(json!({ "coins": 60 }))).await;
    assert_eq!(v["error"], "not_enough_coins");
    // The room hears about it from the server.
    let sent = t.rooms.sent.lock().unwrap();
    assert!(sent.iter().any(|(r, topic, _, d)| r == &room && topic == "srv" && d["t"] == "tip" && d["coins"] == 50));
}

#[sqlx::test(migrations = "./migrations")]
async fn free_coins_cant_be_tipped_and_spending_lowers_what_can(db: PgPool) {
    let t = build(db, |_| {}, None);
    on(&t, &["creator_rooms"]).await;
    flag(&t, "creator_rooms", json!({ "min_karma": 0, "requires_verified": false })).await;
    let (a, _aid, b, bid, _c, _) = room_people(&t).await;
    let (_, v) = call(&t.app, "POST", "/v1/rooms", Some(&a), Some(json!({ "kind": "creator", "topic": "Startups" }))).await;
    let room = v["room_id"].as_str().unwrap().to_string();
    call(&t.app, "POST", &format!("/v1/rooms/{room}/join"), Some(&b), None).await;
    // 500 coins won in games: none of them can become creator earnings.
    give_coins(&t, &bid, 500).await;
    let (_, v) = call(&t.app, "POST", &format!("/v1/rooms/{room}/tips"), Some(&b), Some(json!({ "coins": 50 }))).await;
    assert_eq!(v["error"], "not_enough_coins");
    assert_eq!(coins(&t, &bid).await, 500);
    // 100 bought, then 80 spent elsewhere: only 20 are left to tip.
    give_bought_coins(&t, &bid, 100).await;
    sqlx::query("UPDATE users SET coins = coins - 80 WHERE id = $1::uuid").bind(&bid).execute(&t.db).await.unwrap();
    let (tippable,): (i32,) = sqlx::query_as("SELECT tippable_coins FROM users WHERE id = $1::uuid").bind(&bid).fetch_one(&t.db).await.unwrap();
    assert_eq!(tippable, 20);
    let (s, _) = call(&t.app, "POST", &format!("/v1/rooms/{room}/tips"), Some(&b), Some(json!({ "coins": 25 }))).await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    let (s, _) = call(&t.app, "POST", &format!("/v1/rooms/{room}/tips"), Some(&b), Some(json!({ "coins": 20 }))).await;
    assert_eq!(s, StatusCode::OK);
    let (hold,): (bool,) = sqlx::query_as("SELECT hold_until > now() + interval '100 days' FROM tips LIMIT 1").fetch_one(&t.db).await.unwrap();
    assert!(hold, "tips wait out the refund window");
}

#[sqlx::test(migrations = "./migrations")]
async fn someone_not_in_a_room_is_taken_out_of_its_livekit_room(db: PgPool) {
    let t = build(db, |_| {}, None);
    on(&t, &["group_rooms"]).await;
    flag(&t, "group_rooms", json!({ "min_karma": 0, "requires_verified": false })).await;
    let (a, aid, b, bid, _c, _) = room_people(&t).await;
    let (_, v) = call(&t.app, "POST", "/v1/rooms", Some(&a), Some(json!({ "kind": "group", "topic": "Cricket" }))).await;
    let room = v["room_id"].as_str().unwrap().to_string();
    call(&t.app, "POST", &format!("/v1/rooms/{room}/join"), Some(&b), None).await;
    call(&t.app, "POST", &format!("/v1/rooms/{room}/remove"), Some(&a), Some(json!({ "user_id": bid }))).await;
    // b still has a LiveKit token and comes back in with it.
    *t.rooms.present.lock().unwrap() = Some(vec![aid.clone(), bid.clone()]);
    t.rooms.calls.lock().unwrap().clear();
    tapri_server::routes::rooms::enforce_members(&t.state).await;
    let calls = t.rooms.calls.lock().unwrap().clone();
    assert!(calls.iter().any(|c| c == &format!("remove:{room}:{bid}")), "{calls:?}");
    assert!(!calls.iter().any(|c| c.contains(&aid)), "{calls:?}");
}
