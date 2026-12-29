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
    T { app: tapri_server::build_app(state), rooms, db }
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
