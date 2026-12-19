//! End-to-end API tests against a real Postgres (one fresh database per test).
//! Run with DATABASE_URL pointing at a Postgres the tests may create databases in.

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
use tapri_server::state::AppState;
use tower::ServiceExt;

const ADMIN: &str = "test-admin-token";

fn app(db: PgPool) -> Router {
    let cfg = Config::for_tests("unused");
    let otp = Arc::new(DevOtpSender { code: "123456".into() });
    let state = AppState::new(
        db,
        cfg,
        otp,
        Arc::new(FakeRoomService::default()),
        Arc::new(ScriptedBuddy),
        Arc::new(DevVerifier { allow: true }),
    );
    tapri_server::build_app(state)
}

async fn call(app: &Router, method: &str, path: &str, token: Option<&str>, body: Option<Value>) -> (StatusCode, Value) {
    let mut req = Request::builder().method(method).uri(path);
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

async fn sign_in(app: &Router, phone: &str, device: &str) -> (StatusCode, Value) {
    let (s, v) = call(app, "POST", "/v1/auth/otp", None, Some(json!({ "phone": phone }))).await;
    if s != StatusCode::OK {
        return (s, v);
    }
    call(app, "POST", "/v1/auth/verify", None, Some(json!({ "phone": phone, "code": "123456", "device_id": device }))).await
}

/// Signs up a complete adult user and returns (token, user id).
async fn adult(app: &Router, phone: &str, nick: &str, interests: &[&str]) -> (String, String) {
    let (s, v) = sign_in(app, phone, &format!("dev-{phone}")).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let token = v["token"].as_str().unwrap().to_string();
    let (s, v) = call(
        app,
        "PUT",
        "/v1/me/profile",
        Some(&token),
        Some(json!({
            "nickname": nick, "avatar": "chai", "date_of_birth": "1998-04-12",
            "interests": interests, "languages": ["Hindi", "English"], "accept_rules_version": 1
        })),
    )
    .await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v["status"], "active", "{v}");
    assert_eq!(v["missing"], json!([]));
    let id = v["id"].as_str().unwrap().to_string();
    (token, id)
}

async fn pair(app: &Router, a: &str, b: &str) -> (Value, Value) {
    let (s, w) = call(app, "POST", "/v1/match/join", Some(a), Some(json!({ "mode": "text" }))).await;
    assert_eq!(s, StatusCode::OK, "{w}");
    assert_eq!(w["status"], "waiting");
    let (s, mb) = call(app, "POST", "/v1/match/join", Some(b), Some(json!({ "mode": "text" }))).await;
    assert_eq!(s, StatusCode::OK, "{mb}");
    assert_eq!(mb["status"], "matched", "{mb}");
    let (_, ma) = call(app, "GET", "/v1/match/poll", Some(a), None).await;
    assert_eq!(ma["status"], "matched", "{ma}");
    (ma, mb)
}

#[sqlx::test(migrations = "./migrations")]
async fn sign_up_flow(db: PgPool) {
    let app = app(db);
    let (s, v) = sign_in(&app, "98765 43210", "dev-1").await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v["new_user"], true);
    // The app picks its first screen from this list, so sign-in must send it.
    assert_eq!(v["me"]["missing"], json!(["date_of_birth", "nickname", "interests", "languages", "rules"]));
    let token = v["token"].as_str().unwrap();

    // Not finished signing up yet, so matching is refused.
    let (s, v) = call(&app, "POST", "/v1/match/join", Some(token), Some(json!({}))).await;
    assert_eq!(s, StatusCode::FORBIDDEN);
    assert_eq!(v["error"], "profile_incomplete");

    // Too few interests: still pending and says what's missing.
    let (s, v) = call(&app, "PUT", "/v1/me/profile", Some(token),
        Some(json!({ "nickname": "ChaiLover", "date_of_birth": "2000-01-01", "interests": ["Cricket"] }))).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v["status"], "pending");
    assert_eq!(v["missing"], json!(["interests", "languages", "rules"]));
    let (_, cfg) = call(&app, "GET", "/v1/config", Some(token), None).await;
    assert_eq!(cfg["me"]["missing"], json!(["interests", "languages", "rules"]));

    // Contact details in a nickname are refused.
    let (s, _) = call(&app, "PUT", "/v1/me/profile", Some(token), Some(json!({ "nickname": "call 9876543210" }))).await;
    assert_eq!(s, StatusCode::BAD_REQUEST);

    let (s, v) = call(&app, "PUT", "/v1/me/profile", Some(token),
        Some(json!({ "interests": ["Cricket", "Music", "Movies"], "languages": ["Hindi"], "accept_rules_version": 1 }))).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v["status"], "active", "{v}");

    // Date of birth can't be changed later.
    let (s, _) = call(&app, "PUT", "/v1/me/profile", Some(token), Some(json!({ "date_of_birth": "1990-01-01" }))).await;
    assert_eq!(s, StatusCode::BAD_REQUEST);

    let (s, v) = call(&app, "GET", "/v1/config", Some(token), None).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v["flags"]["banner_ads"]["on"], true);
    assert_eq!(v["flags"]["report_attach_messages"]["config"]["count"], 20);
    assert_eq!(v["flags"]["voice_chat"]["on"], false);
    assert!(v["flags"].get("admin_dashboard").is_none(), "internal flags stay hidden");
    assert_eq!(v["limits"]["skips_left"], 20);

    // Wrong code is refused; logout ends the session.
    let (s, _) = call(&app, "POST", "/v1/auth/verify", None, Some(json!({ "phone": "9876543210", "code": "000000", "device_id": "x" }))).await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    let (s, _) = call(&app, "POST", "/v1/me/logout", Some(token), None).await;
    assert_eq!(s, StatusCode::OK);
    let (s, _) = call(&app, "GET", "/v1/me", Some(token), None).await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
}

#[sqlx::test(migrations = "./migrations")]
async fn under_18_is_banned_by_number(db: PgPool) {
    let app = app(db);
    let (_, v) = sign_in(&app, "9123456780", "dev-kid").await;
    let token = v["token"].as_str().unwrap();
    let year = chrono::Utc::now().format("%Y").to_string().parse::<i32>().unwrap() - 15;
    let (s, v) = call(&app, "PUT", "/v1/me/profile", Some(token), Some(json!({ "date_of_birth": format!("{year}-06-01") }))).await;
    assert_eq!(s, StatusCode::FORBIDDEN, "{v}");
    let (s, v) = call(&app, "POST", "/v1/auth/otp", None, Some(json!({ "phone": "9123456780" }))).await;
    assert_eq!(s, StatusCode::FORBIDDEN, "{v}");
    assert_eq!(v["error"], "banned");
}

#[sqlx::test(migrations = "./migrations")]
async fn match_chat_and_skip(db: PgPool) {
    let app = app(db.clone());
    let (a, _) = adult(&app, "9000000001", "Asha", &["Cricket", "Music", "Movies"]).await;
    let (b, _) = adult(&app, "9000000002", "Bilal", &["Cricket", "Coding", "Food"]).await;
    let (ma, mb) = pair(&app, &a, &b).await;
    assert_eq!(ma["room_id"], mb["room_id"]);
    assert_eq!(ma["peer"]["nickname"], "Bilal");
    assert_eq!(mb["peer"]["nickname"], "Asha");
    assert!(ma["token"].as_str().unwrap().len() > 50);
    assert!(ma["shared_interests"].as_array().unwrap().iter().any(|i| i == "Cricket"));
    assert!(ma.get("icebreaker").is_none(), "icebreakers flag is off by default");

    // No message table exists: the server never sees chat text.
    let tables: Vec<(String,)> = sqlx::query_as("SELECT table_name::text FROM information_schema.tables WHERE table_schema = 'public'")
        .fetch_all(&db).await.unwrap();
    assert!(!tables.iter().any(|(t,)| t.contains("message")), "{tables:?}");

    let room = ma["room_id"].as_str().unwrap();
    let (s, v) = call(&app, "POST", "/v1/match/leave", Some(&a), Some(json!({ "room_id": room, "reason": "skip" }))).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v["skips_left"], 19);

    // The same two aren't paired again straight away.
    let (_, w) = call(&app, "POST", "/v1/match/join", Some(&a), Some(json!({}))).await;
    assert_eq!(w["status"], "waiting");
    let (_, w) = call(&app, "POST", "/v1/match/join", Some(&b), Some(json!({}))).await;
    assert_eq!(w["status"], "waiting", "{w}");
    let (_, v) = call(&app, "POST", "/v1/match/cancel", Some(&a), None).await;
    assert_eq!(v["status"], "idle");

    // Other people can't end someone else's chat.
    let (c, _) = adult(&app, "9000000003", "Chitra", &["Art", "Music", "Books"]).await;
    let (s, _) = call(&app, "POST", "/v1/match/leave", Some(&c), Some(json!({ "room_id": room }))).await;
    assert_eq!(s, StatusCode::NOT_FOUND);
}

#[sqlx::test(migrations = "./migrations")]
async fn report_keeps_last_20_and_admin_bans(db: PgPool) {
    let app = app(db.clone());
    let (a, _) = adult(&app, "9000000011", "Asha", &["Cricket", "Music", "Movies"]).await;
    let (b, b_id) = adult(&app, "9000000012", "Bad", &["Cricket", "Coding", "Food"]).await;
    let (ma, _) = pair(&app, &a, &b).await;
    // The reporter has had the app a while: one severe report from a day-old
    // account pauses someone at once.
    sqlx::query("UPDATE users SET created_at = now() - interval '3 days' WHERE nickname = 'Asha'").execute(&db).await.unwrap();
    let messages: Vec<Value> = (0..25).map(|i| json!({ "from": if i % 2 == 0 { "them" } else { "me" }, "text": format!("msg {i}") })).collect();
    let (s, v) = call(&app, "POST", "/v1/reports", Some(&a), Some(json!({
        "room_id": ma["room_id"], "reported_user_id": b_id, "reason": "sexual", "messages": messages
    }))).await;
    assert_eq!(s, StatusCode::OK, "{v}");

    // A sexual-content report pauses the reported person until a moderator looks.
    let (s, v) = call(&app, "POST", "/v1/match/join", Some(&b), Some(json!({}))).await;
    assert_eq!(s, StatusCode::FORBIDDEN, "{v}");
    assert_eq!(v["error"], "paused");

    let (s, _) = call(&app, "GET", "/v1/admin/reports", Some("wrong"), None).await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
    let (s, v) = call(&app, "GET", "/v1/admin/reports", Some(ADMIN), None).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let r = &v["reports"][0];
    let kept = r["messages"].as_array().unwrap();
    assert_eq!(kept.len(), 20);
    assert_eq!(kept[0]["text"], "msg 5");
    assert_eq!(kept[19]["text"], "msg 24");

    let id = r["id"].as_str().unwrap();
    let (s, v) = call(&app, "POST", &format!("/v1/admin/reports/{id}/resolve"), Some(ADMIN), Some(json!({ "action": "ban" }))).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let left: (Option<Value>,) = sqlx::query_as("SELECT messages FROM reports WHERE id = $1::uuid").bind(id).fetch_one(&db).await.unwrap();
    assert!(left.0.is_none(), "messages are cleared once handled");

    let (s, _) = call(&app, "GET", "/v1/me", Some(&b), None).await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
    let (s, v) = call(&app, "POST", "/v1/auth/otp", None, Some(json!({ "phone": "9000000012" }))).await;
    assert_eq!(s, StatusCode::FORBIDDEN, "{v}");
    // A new number on the same phone is refused too.
    let (s, _) = sign_in(&app, "9000000099", "dev-9000000012").await;
    assert_eq!(s, StatusCode::FORBIDDEN);

    let (_, st) = call(&app, "GET", "/v1/admin/stats", Some(ADMIN), None).await;
    assert!(st["active_bans"].as_i64().unwrap() >= 2, "{st}");
}

#[sqlx::test(migrations = "./migrations")]
async fn report_needs_a_real_match(db: PgPool) {
    let app = app(db);
    let (a, _) = adult(&app, "9000000021", "Asha", &["Cricket", "Music", "Movies"]).await;
    let (_, b_id) = adult(&app, "9000000022", "Stranger", &["Art", "Music", "Books"]).await;
    let (s, _) = call(&app, "POST", "/v1/reports", Some(&a), Some(json!({ "reported_user_id": b_id, "reason": "spam" }))).await;
    assert_eq!(s, StatusCode::NOT_FOUND, "can't report someone you never chatted with");
}

#[sqlx::test(migrations = "./migrations")]
async fn admin_flags_and_paid_features(db: PgPool) {
    let app = app(db);
    let (a, _) = adult(&app, "9000000031", "Asha", &["Cricket", "Music", "Movies"]).await;

    // Voice is off for everyone until switched on.
    let (s, v) = call(&app, "POST", "/v1/match/join", Some(&a), Some(json!({ "mode": "voice" }))).await;
    assert_eq!(s, StatusCode::FORBIDDEN, "{v}");

    let (s, v) = call(&app, "PATCH", "/v1/admin/flags/interest_matching", Some(ADMIN), Some(json!({ "enabled": true }))).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let (_, v) = call(&app, "GET", "/v1/config", Some(&a), None).await;
    assert_eq!(v["flags"]["interest_matching"]["on"], true);
    assert_eq!(v["flags"]["interest_matching"]["locked"], true, "free users see it locked: {v}");

    // Buying Plus unlocks it and removes the skip limit.
    let (s, v) = call(&app, "POST", "/v1/purchases/verify", Some(&a), Some(json!({ "product_id": "plus_monthly", "purchase_token": "test_abc" }))).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v["plus"], true);
    // A subscription keeps its token when it renews, so the buyer can check it
    // again; nobody else can use it.
    let (s, _) = call(&app, "POST", "/v1/purchases/verify", Some(&a), Some(json!({ "product_id": "plus_monthly", "purchase_token": "test_abc" }))).await;
    assert_eq!(s, StatusCode::OK, "the buyer may check a renewal");
    let (b, _) = adult(&app, "9000000032", "Bilal", &["Cricket", "Music", "Movies"]).await;
    let (s, _) = call(&app, "POST", "/v1/purchases/verify", Some(&b), Some(json!({ "product_id": "plus_monthly", "purchase_token": "test_abc" }))).await;
    assert_eq!(s, StatusCode::BAD_REQUEST, "someone else can't use the token");
    let (_, v) = call(&app, "GET", "/v1/config", Some(&a), None).await;
    assert_eq!(v["flags"]["interest_matching"]["locked"], false, "{v}");
    assert!(v["limits"]["skips_left"].is_null());

    // Coins and streaks.
    call(&app, "PATCH", "/v1/admin/flags/daily_streaks", Some(ADMIN), Some(json!({ "enabled": true }))).await;
    let (s, v) = call(&app, "POST", "/v1/rewards/streak", Some(&a), None).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v["coins_added"], 10);
    let (s, _) = call(&app, "POST", "/v1/rewards/streak", Some(&a), None).await;
    assert_eq!(s, StatusCode::BAD_REQUEST);

    // Rewarded ads add skips when on.
    let (s, _) = call(&app, "POST", "/v1/rewards/skips", Some(&a), None).await;
    assert_eq!(s, StatusCode::FORBIDDEN);

    let (s, v) = call(&app, "PATCH", "/v1/admin/flags/nope", Some(ADMIN), Some(json!({ "enabled": true }))).await;
    assert_eq!(s, StatusCode::NOT_FOUND, "{v}");
}

#[sqlx::test(migrations = "./migrations")]
async fn friends_need_both_sides(db: PgPool) {
    let app = app(db);
    call(&app, "PATCH", "/v1/admin/flags/add_friend", Some(ADMIN), Some(json!({ "enabled": true }))).await;
    let (a, _) = adult(&app, "9000000041", "Asha", &["Cricket", "Music", "Movies"]).await;
    let (b, _) = adult(&app, "9000000042", "Bilal", &["Cricket", "Coding", "Food"]).await;
    let (ma, _) = pair(&app, &a, &b).await;
    let room = ma["room_id"].clone();
    let (_, v) = call(&app, "POST", "/v1/friends", Some(&a), Some(json!({ "room_id": room }))).await;
    assert_eq!(v["status"], "requested", "{v}");
    let (_, v) = call(&app, "POST", "/v1/friends", Some(&b), Some(json!({ "room_id": room }))).await;
    assert_eq!(v["status"], "friends", "{v}");
    let (_, v) = call(&app, "GET", "/v1/friends", Some(&a), None).await;
    assert_eq!(v["friends"][0]["nickname"], "Bilal");
}

#[sqlx::test(migrations = "./migrations")]
async fn delete_account_in_app_and_on_web(db: PgPool) {
    let app = app(db.clone());
    let (a, a_id) = adult(&app, "9000000051", "Asha", &["Cricket", "Music", "Movies"]).await;
    let (s, _) = call(&app, "DELETE", "/v1/me", Some(&a), None).await;
    assert_eq!(s, StatusCode::OK);
    let row: (String, Option<String>) = sqlx::query_as("SELECT status, nickname FROM users WHERE id = $1::uuid").bind(&a_id).fetch_one(&db).await.unwrap();
    assert_eq!(row, ("deleted".to_string(), None));

    let (_, b_id) = adult(&app, "9000000052", "Bilal", &["Cricket", "Coding", "Food"]).await;
    let form = |body: &str| {
        Request::builder().method("POST").uri("/account/delete")
            .header("content-type", "application/x-www-form-urlencoded")
            .body(Body::from(body.to_string())).unwrap()
    };
    let res = app.clone().oneshot(form("phone=9000000052&step=send")).await.unwrap();
    let html = String::from_utf8(res.into_body().collect().await.unwrap().to_bytes().to_vec()).unwrap();
    assert!(html.contains("name=\"code\""), "{html}");
    let res = app.clone().oneshot(form("phone=9000000052&code=123456&step=confirm")).await.unwrap();
    let html = String::from_utf8(res.into_body().collect().await.unwrap().to_bytes().to_vec()).unwrap();
    assert!(html.contains("deleted"), "{html}");
    let row: (String,) = sqlx::query_as("SELECT status FROM users WHERE id = $1::uuid").bind(&b_id).fetch_one(&db).await.unwrap();
    assert_eq!(row.0, "deleted");
}

#[sqlx::test(migrations = "./migrations")]
async fn public_pages_and_grievance(db: PgPool) {
    let app = app(db);
    let (s, v) = call(&app, "GET", "/admin/", None, None).await;
    assert_eq!(s, StatusCode::OK);
    assert!(v.as_str().unwrap().contains("Tapri admin"));
    for path in ["/rules", "/privacy", "/terms", "/grievance", "/account/delete", "/healthz", "/v1/status"] {
        let (s, _) = call(&app, "GET", path, None, None).await;
        assert_eq!(s, StatusCode::OK, "{path}");
    }
    let (a, _) = adult(&app, "9000000061", "Asha", &["Cricket", "Music", "Movies"]).await;
    let (s, v) = call(&app, "POST", "/v1/grievances", Some(&a), Some(json!({ "contact": "me@example.com", "message": "Someone was rude to me in chat." }))).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let (_, v) = call(&app, "GET", "/v1/admin/grievances", Some(ADMIN), None).await;
    assert_eq!(v["grievances"].as_array().unwrap().len(), 1);
}

#[sqlx::test(migrations = "./migrations")]
async fn voice_has_a_daily_limit_for_free_users(db: PgPool) {
    let app = app(db.clone());
    call(&app, "PATCH", "/v1/admin/flags/voice_chat", Some(ADMIN), Some(json!({ "enabled": true }))).await;
    let (a, _) = adult(&app, "9000000051", "Asha", &["Cricket", "Music", "Movies"]).await;
    let mut others = Vec::new();
    for (i, n) in ["Bilal", "Chitra", "Dev"].iter().enumerate() {
        others.push(adult(&app, &format!("900000005{}", i + 2), n, &["Cricket", "Coding", "Food"]).await.0);
    }

    // Voice needs a verified account.
    let (s, v) = call(&app, "POST", "/v1/match/join", Some(&a), Some(json!({ "mode": "voice" }))).await;
    assert_eq!(s, StatusCode::FORBIDDEN, "{v}");
    sqlx::query("UPDATE users SET verified = TRUE").execute(&db).await.unwrap();

    for (i, b) in others.iter().enumerate() {
        let (s, w) = call(&app, "POST", "/v1/match/join", Some(&a), Some(json!({ "mode": "voice" }))).await;
        assert_eq!(s, StatusCode::OK, "round {i}: {w}");
        let (s, m) = call(&app, "POST", "/v1/match/join", Some(b), Some(json!({ "mode": "voice" }))).await;
        assert_eq!(m["status"], "matched", "round {i}: {s} {m}");
        assert_eq!(m["mode"], "voice");
        let room = m["room_id"].clone();
        call(&app, "GET", "/v1/match/poll", Some(&a), None).await;
        call(&app, "POST", "/v1/match/leave", Some(&a), Some(json!({ "room_id": room, "reason": "left" }))).await;
        call(&app, "POST", "/v1/match/leave", Some(b), Some(json!({ "room_id": room, "reason": "left" }))).await;
    }
    let (s, v) = call(&app, "POST", "/v1/match/join", Some(&a), Some(json!({ "mode": "voice" }))).await;
    assert_eq!(s, StatusCode::TOO_MANY_REQUESTS, "{v}");
    assert_eq!(v["error"], "daily_limit");
    // Text still works.
    let (s, _) = call(&app, "POST", "/v1/match/join", Some(&a), Some(json!({ "mode": "text" }))).await;
    assert_eq!(s, StatusCode::OK);
}

#[sqlx::test(migrations = "./migrations")]
async fn gifts_cannot_spend_the_same_coins_twice(db: PgPool) {
    let app = app(db.clone());
    call(&app, "PATCH", "/v1/admin/flags/gifts_coins", Some(ADMIN), Some(json!({ "enabled": true }))).await;
    let (a, _) = adult(&app, "9000000061", "Asha", &["Cricket", "Music", "Movies"]).await;
    let (b, _) = adult(&app, "9000000062", "Bilal", &["Cricket", "Coding", "Food"]).await;
    let (ma, _) = pair(&app, &a, &b).await;
    let room = ma["room_id"].clone();
    let (_, gifts) = call(&app, "GET", "/v1/gifts", Some(&a), None).await;
    let gift = gifts["gifts"][0].clone();
    let cost = gift["cost"].as_i64().unwrap();
    // Exactly enough for one gift.
    sqlx::query("UPDATE users SET coins = $1 WHERE nickname = 'Asha'").bind(cost as i32).execute(&db).await.unwrap();

    let body = json!({ "room_id": room, "gift_key": gift["key"] });
    let tries = (0..8).map(|_| call(&app, "POST", "/v1/gifts", Some(&a), Some(body.clone())));
    let results = futures::future::join_all(tries).await;
    let ok = results.iter().filter(|(s, _)| *s == StatusCode::OK).count();
    assert_eq!(ok, 1, "only one gift goes through: {results:?}");
    let (coins, logged): (i32, i64) = sqlx::query_as(
        "SELECT u.coins, (SELECT count(*) FROM gift_log) FROM users u WHERE nickname = 'Asha'",
    )
    .fetch_one(&db)
    .await
    .unwrap();
    assert_eq!(coins, 0);
    assert_eq!(logged, 1);

    // A gift to a chat you're not in is refused.
    let (c, _) = adult(&app, "9000000063", "Chitra", &["Cricket", "Coding", "Food"]).await;
    let (s, _) = call(&app, "POST", "/v1/gifts", Some(&c), Some(body)).await;
    assert_eq!(s, StatusCode::NOT_FOUND);
}
