//! One test for each problem found in the security review (docs/security/report.md).
//! Each test is the attack that worked before the fix.

use std::collections::HashMap;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::Arc;

use axum::body::Body;
use axum::http::{Request, StatusCode};
use axum::Router;
use base64::Engine;
use http_body_util::BodyExt;
use p256::ecdsa::signature::Signer;
use p256::ecdsa::SigningKey;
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

async fn skips_left(app: &Router, token: &str) -> i64 {
    let (_, v) = call(app, "GET", "/v1/config", Some(token), None).await;
    v["limits"]["skips_left"].as_i64().unwrap()
}

// ---- Sign-in codes ----

#[sqlx::test(migrations = "./migrations")]
async fn parallel_wrong_codes_get_three_tries_in_all(db: PgPool) {
    let t = build(db, |_| {}, None);
    assert_eq!(otp(&t.app, "9100000001").await.0, StatusCode::OK);
    let guesses = (0..25).map(|i| {
        let app = t.app.clone();
        async move { verify(&app, "9100000001", &format!("{:06}", 200000 + i)).await }
    });
    let results = futures::future::join_all(guesses).await;
    let checked = results.iter().filter(|(_, v)| v["error"] == "bad_code").count();
    assert_eq!(checked, 3, "only three guesses may be checked: {results:?}");
    assert!(results.iter().all(|(_, v)| v["error"] == "bad_code" || v["error"] == "otp_attempts"));

    // Even the right code is refused now, and a new code doesn't give new tries.
    assert_eq!(verify(&t.app, "9100000001", "123456").await.1["error"], "otp_attempts");
    assert_eq!(otp(&t.app, "9100000001").await.0, StatusCode::OK);
    assert_eq!(verify(&t.app, "9100000001", "123456").await.1["error"], "otp_attempts");
}

#[sqlx::test(migrations = "./migrations")]
async fn a_code_works_once_even_in_parallel(db: PgPool) {
    let t = build(db, |_| {}, None);
    assert_eq!(otp(&t.app, "9100000002").await.0, StatusCode::OK);
    let tries = (0..6).map(|_| {
        let app = t.app.clone();
        async move { verify(&app, "9100000002", "123456").await }
    });
    let results = futures::future::join_all(tries).await;
    assert_eq!(results.iter().filter(|(s, _)| *s == StatusCode::OK).count(), 1, "{results:?}");
}

#[sqlx::test(migrations = "./migrations")]
async fn one_number_gets_three_codes_per_window_even_in_parallel(db: PgPool) {
    let t = build(db, |_| {}, None);
    let sends = (0..10).map(|_| {
        let app = t.app.clone();
        async move { otp(&app, "9100000003").await }
    });
    let results = futures::future::join_all(sends).await;
    assert_eq!(results.iter().filter(|(s, _)| *s == StatusCode::OK).count(), 3, "{results:?}");
}

#[sqlx::test(migrations = "./migrations")]
async fn one_address_cant_spray_codes_at_many_numbers(db: PgPool) {
    let t = build(db, |_| {}, None);
    let ip = "203.0.113.7";
    for i in 0..10 {
        let (s, v) = call_ip(&t.app, ip, "POST", "/v1/auth/otp", None, Some(json!({ "phone": format!("91000001{i:02}") }))).await;
        assert_eq!(s, StatusCode::OK, "{v}");
    }
    let (s, v) = call_ip(&t.app, ip, "POST", "/v1/auth/otp", None, Some(json!({ "phone": "9100000199" }))).await;
    assert_eq!(s, StatusCode::TOO_MANY_REQUESTS);
    assert_eq!(v["error"], "ip_limit");
    // Someone else on another network is fine.
    assert_eq!(otp(&t.app, "9100000199").await.0, StatusCode::OK);
    // A made-up X-Forwarded-For entry in front of ours doesn't help.
    let spoof = format!("1.2.3.4, {ip}");
    let (s, _) = call_ip(&t.app, &spoof, "POST", "/v1/auth/otp", None, Some(json!({ "phone": "9100000198" }))).await;
    assert_eq!(s, StatusCode::TOO_MANY_REQUESTS);
}

#[sqlx::test(migrations = "./migrations")]
async fn web_delete_page_limits_codes_per_address(db: PgPool) {
    let t = build(db, |_| {}, None);
    let form = |phone: &str| {
        Request::builder()
            .method("POST")
            .uri("/account/delete")
            .header("x-forwarded-for", "198.51.100.4")
            .header("content-type", "application/x-www-form-urlencoded")
            .body(Body::from(format!("phone={phone}&step=send")))
            .unwrap()
    };
    let mut last = String::new();
    for i in 0..6 {
        let res = t.app.clone().oneshot(form(&format!("91000002{i:02}"))).await.unwrap();
        last = String::from_utf8_lossy(&res.into_body().collect().await.unwrap().to_bytes()).into();
    }
    assert!(last.contains("Too many tries"), "{last}");
}

// ---- Admin ----

#[sqlx::test(migrations = "./migrations")]
async fn guessing_the_admin_token_locks_the_address_out(db: PgPool) {
    let t = build(db, |_| {}, None);
    let ip = "192.0.2.50";
    for i in 0..10 {
        let (s, _) = call_ip(&t.app, ip, "GET", "/v1/admin/stats", Some(&format!("guess-{i}")), None).await;
        assert_eq!(s, StatusCode::UNAUTHORIZED);
    }
    // Locked out, even with the right token.
    let (s, _) = call_ip(&t.app, ip, "GET", "/v1/admin/stats", Some(ADMIN), None).await;
    assert_eq!(s, StatusCode::TOO_MANY_REQUESTS);
    // The real admin elsewhere still gets in.
    let (s, _) = call(&t.app, "GET", "/v1/admin/stats", Some(ADMIN), None).await;
    assert_eq!(s, StatusCode::OK);
}

// ---- Skips ----

#[sqlx::test(migrations = "./migrations")]
async fn ending_a_live_chat_any_way_uses_a_skip(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, a_id) = adult(&t.app, "9100000301", "Asha").await;
    let (b, _) = adult(&t.app, "9100000302", "Bilal").await;
    let (c, _) = adult(&t.app, "9100000303", "Chitra").await;
    let (d, _) = adult(&t.app, "9100000304", "Dev").await;
    assert_eq!(skips_left(&t.app, &a).await, 20);

    // "left" used to be free.
    let room = pair(&t.app, &a, &b).await;
    call(&t.app, "POST", "/v1/match/leave", Some(&a), Some(json!({ "room_id": room, "reason": "left" }))).await;
    assert_eq!(skips_left(&t.app, &a).await, 19);
    // The other side's later "they left" doesn't charge anyone again.
    call(&t.app, "POST", "/v1/match/leave", Some(&b), Some(json!({ "room_id": room, "reason": "peer_left" }))).await;
    assert_eq!(skips_left(&t.app, &a).await, 19);
    assert_eq!(skips_left(&t.app, &b).await, 20);

    // Skipping someone who is still in the room is your skip.
    let room = pair(&t.app, &a, &c).await;
    let c_id = sqlx_user_id(&t.app, &c).await;
    *t.rooms.present.lock().unwrap() = Some(vec![c_id, a_id.clone()]);
    let (_, v) = call(&t.app, "POST", "/v1/match/leave", Some(&a), Some(json!({ "room_id": room, "reason": "next" }))).await;
    assert_eq!(v["skips_left"], 18, "{v}");

    // When they really did leave, it's their skip, not yours.
    let room = pair(&t.app, &a, &d).await;
    age_room(&t, &room).await;
    let d_id = sqlx_user_id(&t.app, &d).await;
    *t.rooms.present.lock().unwrap() = Some(vec![d_id]);
    call(&t.app, "POST", "/v1/match/leave", Some(&d), Some(json!({ "room_id": room, "reason": "peer_left" }))).await;
    assert_eq!(skips_left(&t.app, &a).await, 17, "the one who left first pays");
    assert_eq!(skips_left(&t.app, &d).await, 20);
}

/// Makes a chat look older than the no-show window.
async fn age_room(t: &T, room: &str) {
    sqlx::query("UPDATE match_log SET started_at = now() - interval '1 minute' WHERE room_id = $1")
        .bind(room)
        .execute(&t.db)
        .await
        .unwrap();
}

async fn sqlx_user_id(app: &Router, token: &str) -> String {
    let (_, me) = call(app, "GET", "/v1/me", Some(token), None).await;
    me["id"].as_str().unwrap().to_string()
}

#[sqlx::test(migrations = "./migrations")]
async fn leaving_after_a_report_is_free_but_only_after_a_real_report(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, _) = adult(&t.app, "9100000311", "Asha").await;
    let (b, b_id) = adult(&t.app, "9100000312", "Bilal").await;
    let (c, _) = adult(&t.app, "9100000313", "Chitra").await;
    let room = pair(&t.app, &a, &b).await;
    let (s, v) = call(&t.app, "POST", "/v1/reports", Some(&a), Some(json!({ "room_id": room, "reported_user_id": b_id, "reason": "spam" }))).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    call(&t.app, "POST", "/v1/match/leave", Some(&a), Some(json!({ "room_id": room, "reason": "report" }))).await;
    // The person reported can't make the reporter pay by saying they left first.
    call(&t.app, "POST", "/v1/match/leave", Some(&b), Some(json!({ "room_id": room, "reason": "peer_left" }))).await;
    assert_eq!(skips_left(&t.app, &a).await, 20);
    // Saying "report" without reporting is just a skip.
    let room = pair(&t.app, &a, &c).await;
    let (_, v) = call(&t.app, "POST", "/v1/match/leave", Some(&a), Some(json!({ "room_id": room, "reason": "report" }))).await;
    assert_eq!(v["skips_left"], 19);
}

// ---- Reports ----

#[sqlx::test(migrations = "./migrations")]
async fn one_grudge_report_doesnt_pause_anyone(db: PgPool) {
    let t = build(db.clone(), |_| {}, None);
    let (a, _) = adult(&t.app, "9100000401", "Asha").await;
    let (b, b_id) = adult(&t.app, "9100000402", "Bilal").await;
    let (c, _) = adult(&t.app, "9100000403", "Chitra").await;
    sqlx::query("UPDATE users SET created_at = now() - interval '3 days' WHERE nickname IN ('Asha', 'Chitra')").execute(&db).await.unwrap();
    let room = pair(&t.app, &a, &b).await;
    call(&t.app, "POST", "/v1/reports", Some(&a), Some(json!({ "room_id": room, "reported_user_id": b_id, "reason": "harassment" }))).await;
    let (s, v) = call(&t.app, "POST", "/v1/match/join", Some(&b), Some(json!({}))).await;
    assert_eq!(s, StatusCode::OK, "one harassment report alone doesn't pause: {v}");
    call(&t.app, "POST", "/v1/match/cancel", Some(&b), None).await;

    // A second person reporting them does.
    let room = pair(&t.app, &c, &b).await;
    call(&t.app, "POST", "/v1/reports", Some(&c), Some(json!({ "room_id": room, "reported_user_id": b_id, "reason": "hate" }))).await;
    let (s, v) = call(&t.app, "POST", "/v1/match/join", Some(&b), Some(json!({}))).await;
    assert_eq!(s, StatusCode::FORBIDDEN, "{v}");
    assert_eq!(v["error"], "paused");

    // And someone can only file so many reports a day.
    let a_id = sqlx_user_id(&t.app, &a).await;
    sqlx::query(
        "INSERT INTO reports (id, reporter, reported, reason, due_at)
         SELECT gen_random_uuid(), $1::uuid, $2::uuid, 'spam', now() + interval '3 days' FROM generate_series(1, 10)",
    )
    .bind(&a_id)
    .bind(&b_id)
    .execute(&db)
    .await
    .unwrap();
    let (s, v) = call(&t.app, "POST", "/v1/reports", Some(&a), Some(json!({ "reported_user_id": b_id, "reason": "spam" }))).await;
    assert_eq!(s, StatusCode::TOO_MANY_REQUESTS, "{v}");
}

// ---- Coins and rewards ----

#[sqlx::test(migrations = "./migrations")]
async fn the_daily_streak_pays_once_even_in_parallel(db: PgPool) {
    let t = build(db, |_| {}, None);
    call(&t.app, "PATCH", "/v1/admin/flags/daily_streaks", Some(ADMIN), Some(json!({ "enabled": true }))).await;
    let (a, _) = adult(&t.app, "9100000501", "Asha").await;
    let claims = (0..15).map(|_| call(&t.app, "POST", "/v1/rewards/streak", Some(&a), None));
    let results = futures::future::join_all(claims).await;
    assert_eq!(results.iter().filter(|(s, _)| *s == StatusCode::OK).count(), 1, "{results:?}");
    let (_, me) = call(&t.app, "GET", "/v1/me", Some(&a), None).await;
    assert_eq!(me["coins"], 10);
}

#[sqlx::test(migrations = "./migrations")]
async fn rewarded_claims_are_slowed_and_capped(db: PgPool) {
    let t = build(db, |_| {}, None);
    call(&t.app, "PATCH", "/v1/admin/flags/rewarded_ads", Some(ADMIN), Some(json!({ "enabled": true }))).await;
    let (a, _) = adult(&t.app, "9100000511", "Asha").await;
    let claims = (0..20).map(|_| call(&t.app, "POST", "/v1/rewards/skips", Some(&a), None));
    let results = futures::future::join_all(claims).await;
    assert_eq!(results.iter().filter(|(s, _)| *s == StatusCode::OK).count(), 1, "one ad's worth at a time: {results:?}");
    assert_eq!(skips_left(&t.app, &a).await, 25);
}

fn signed(key: &SigningKey, message: &str) -> String {
    let sig: p256::ecdsa::Signature = key.sign(message.as_bytes());
    let b64 = base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(sig.to_der().as_bytes());
    format!("{message}&signature={b64}&key_id=42")
}

#[sqlx::test(migrations = "./migrations")]
async fn with_ssv_only_googles_signed_callback_grants_skips(db: PgPool) {
    let google = SigningKey::from_slice(&[21u8; 32]).unwrap();
    let mut keys = HashMap::new();
    keys.insert("42".to_string(), *google.verifying_key());
    let t = build(db, |c| c.rewarded_ssv_required = true, Some(StaticSsvKeys(keys)));
    call(&t.app, "PATCH", "/v1/admin/flags/rewarded_ads", Some(ADMIN), Some(json!({ "enabled": true }))).await;
    let (a, a_id) = adult(&t.app, "9100000521", "Asha").await;
    let tag = a_id.replace('-', "");

    // The app's own claim adds nothing now.
    let (s, v) = call(&t.app, "POST", "/v1/rewards/skips", Some(&a), None).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(v["added"], 0);
    assert_eq!(skips_left(&t.app, &a).await, 20);

    let msg = format!("ad_network=1&ad_unit=5224354917&reward_amount=5&reward_item=skips&timestamp=1&transaction_id=tx1&user_id={tag}");
    let (s, v) = call(&t.app, "GET", &format!("/v1/rewards/admob-ssv?{}", signed(&google, &msg)), None, None).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(skips_left(&t.app, &a).await, 25);
    // Replaying the same callback adds nothing.
    let (_, v) = call(&t.app, "GET", &format!("/v1/rewards/admob-ssv?{}", signed(&google, &msg)), None, None).await;
    assert_eq!(v["duplicate"], true);
    // A forged one is refused.
    let forger = SigningKey::from_slice(&[22u8; 32]).unwrap();
    let msg2 = msg.replace("tx1", "tx2");
    let (s, _) = call(&t.app, "GET", &format!("/v1/rewards/admob-ssv?{}", signed(&forger, &msg2)), None, None).await;
    assert_eq!(s, StatusCode::FORBIDDEN);
    assert_eq!(skips_left(&t.app, &a).await, 25);
}

#[sqlx::test(migrations = "./migrations")]
async fn a_purchase_token_grants_once_even_in_parallel(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, _) = adult(&t.app, "9100000531", "Asha").await;
    let body = json!({ "product_id": "coins_150", "purchase_token": "test_same_token" });
    let tries = (0..8).map(|_| call(&t.app, "POST", "/v1/purchases/verify", Some(&a), Some(body.clone())));
    let results = futures::future::join_all(tries).await;
    assert_eq!(results.iter().filter(|(s, _)| *s == StatusCode::OK).count(), 1, "{results:?}");
    assert!(results.iter().all(|(s, _)| *s != StatusCode::INTERNAL_SERVER_ERROR), "{results:?}");
    let (_, me) = call(&t.app, "GET", "/v1/me", Some(&a), None).await;
    assert_eq!(me["coins"], 150);
}

// ---- Profile input ----

#[sqlx::test(migrations = "./migrations")]
async fn profile_fields_refuse_contact_details_and_staff_names(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, _) = adult(&t.app, "9100000601", "Asha").await;
    for body in [
        json!({ "region": "insta riya.k 98765 43210" }),
        json!({ "nickname": "Tapri Support" }),
        json!({ "nickname": "call ९८७६५४३२१०" }),
    ] {
        let (s, v) = call(&t.app, "PUT", "/v1/me/profile", Some(&a), Some(body.clone())).await;
        assert_eq!(s, StatusCode::BAD_REQUEST, "{body} -> {v}");
    }
    let (s, _) = call(&t.app, "PUT", "/v1/me/profile", Some(&a), Some(json!({ "region": "Pune, Maharashtra" }))).await;
    assert_eq!(s, StatusCode::OK);
}

#[sqlx::test(migrations = "./migrations")]
async fn an_under_18_ban_covers_the_phone_too(db: PgPool) {
    let t = build(db, |_| {}, None);
    assert_eq!(otp(&t.app, "9100000701").await.0, StatusCode::OK);
    let (_, v) = call(&t.app, "POST", "/v1/auth/verify", None, Some(json!({ "phone": "9100000701", "code": "123456", "device_id": "kid-phone" }))).await;
    let token = v["token"].as_str().unwrap();
    let year = chrono::Utc::now().format("%Y").to_string().parse::<i32>().unwrap() - 15;
    let (s, _) = call(&t.app, "PUT", "/v1/me/profile", Some(token), Some(json!({ "date_of_birth": format!("{year}-06-01") }))).await;
    assert_eq!(s, StatusCode::FORBIDDEN);
    // A second number on the same phone.
    assert_eq!(otp(&t.app, "9100000702").await.0, StatusCode::OK);
    let (s, v) = call(&t.app, "POST", "/v1/auth/verify", None, Some(json!({ "phone": "9100000702", "code": "123456", "device_id": "kid-phone" }))).await;
    assert_eq!(s, StatusCode::FORBIDDEN, "{v}");
}

// ---- Responses ----

#[sqlx::test(migrations = "./migrations")]
async fn bad_bodies_get_json_errors_and_pages_get_safety_headers(db: PgPool) {
    let t = build(db, |_| {}, None);
    let req = Request::builder()
        .method("POST")
        .uri("/v1/auth/otp")
        .header("content-type", "application/json")
        .body(Body::from("{not json"))
        .unwrap();
    let res = t.app.clone().oneshot(req).await.unwrap();
    assert!(res.status().is_client_error());
    let v: Value = serde_json::from_slice(&res.into_body().collect().await.unwrap().to_bytes()).expect("a JSON body");
    assert_eq!(v["error"], "bad_body");

    let res = t.app.clone().oneshot(Request::builder().uri("/rules").body(Body::empty()).unwrap()).await.unwrap();
    let h = res.headers();
    assert_eq!(h["x-content-type-options"], "nosniff");
    assert_eq!(h["x-frame-options"], "DENY");
    assert!(h["content-security-policy"].to_str().unwrap().contains("frame-ancestors 'none'"));
    assert_eq!(h["cache-control"], "no-store");
}

// =====================================================================
// Round 2: a second, deeper attack. Each test is an attack that worked.
// =====================================================================

async fn join(app: &Router, token: &str) -> Value {
    call(app, "POST", "/v1/match/join", Some(token), Some(json!({ "mode": "text" }))).await.1
}

async fn open_rooms(t: &T, user: &str) -> i64 {
    let n: (i64,) = sqlx::query_as("SELECT count(*) FROM match_log WHERE (user_a = $1::uuid OR user_b = $1::uuid) AND ended_at IS NULL")
        .bind(user)
        .fetch_one(&t.db)
        .await
        .unwrap();
    n.0
}

/// Signs up an adult on a given phone (device id), for same-phone attacks.
async fn adult_on(app: &Router, phone: &str, nick: &str, device: &str) -> (String, String) {
    assert_eq!(otp(app, phone).await.0, StatusCode::OK);
    let (s, v) = call(app, "POST", "/v1/auth/verify", None, Some(json!({ "phone": phone, "code": "123456", "device_id": device }))).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let token = v["token"].as_str().unwrap().to_string();
    let (s, v) = call(app, "PUT", "/v1/me/profile", Some(&token), Some(json!({
        "nickname": nick, "avatar": "chai", "date_of_birth": "1998-04-12",
        "interests": ["Cricket", "Music", "Movies"], "languages": ["Hindi"], "accept_rules_version": 1
    }))).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    (token, v["id"].as_str().unwrap().to_string())
}

#[sqlx::test(migrations = "./migrations")]
async fn r2_starting_a_new_match_without_leaving_still_uses_a_skip(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, a_id) = adult(&t.app, "9100001001", "Asha").await;
    let mut victims = vec![];
    for i in 0..3 {
        victims.push(adult(&t.app, &format!("91000010{:02}", 10 + i), &format!("Victim{i}")).await);
    }
    *t.rooms.present.lock().unwrap() = Some(vec![a_id.clone()]);
    for (v, v_id) in &victims {
        t.rooms.present.lock().unwrap().as_mut().unwrap().push(v_id.clone());
        assert_eq!(join(&t.app, v).await["status"], "waiting");
        assert_eq!(join(&t.app, &a).await["status"], "matched");
    }
    // Before: 20 skips left after three chats and no open chat was ever closed.
    assert_eq!(skips_left(&t.app, &a).await, 18, "each new match after the first ends the last one");
    assert_eq!(open_rooms(&t, &a_id).await, 1, "only the newest chat is live");
}

#[sqlx::test(migrations = "./migrations")]
async fn r2_a_match_found_while_away_is_handed_over_or_closed(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, a_id) = adult(&t.app, "9100001101", "Asha").await;
    let (b, _) = adult(&t.app, "9100001102", "Bilal").await;
    let (c, c_id) = adult(&t.app, "9100001103", "Chitra").await;
    let (d, _) = adult(&t.app, "9100001104", "Dev").await;
    // Asha waits, Bilal matches her; Asha taps Start again before her phone polls.
    join(&t.app, &a).await;
    let m = join(&t.app, &b).await;
    let again = join(&t.app, &a).await;
    assert_eq!(again["room_id"], m["room_id"], "she gets the chat that was waiting for her");
    assert_eq!(skips_left(&t.app, &a).await, 20);
    assert_eq!(open_rooms(&t, &a_id).await, 1);
    // Chitra waits, Dev matches her, Chitra cancels before seeing it.
    join(&t.app, &c).await;
    join(&t.app, &d).await;
    call(&t.app, "POST", "/v1/match/cancel", Some(&c), None).await;
    assert_eq!(open_rooms(&t, &c_id).await, 0, "Dev isn't left waiting in an empty room");
    assert_eq!(skips_left(&t.app, &c).await, 20);
    assert_eq!(skips_left(&t.app, &d).await, 20);
}

#[sqlx::test(migrations = "./migrations")]
async fn r2_the_one_who_skips_pays_not_the_one_left_behind(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, a_id) = adult(&t.app, "9100001201", "Asha").await;
    let (b, b_id) = adult(&t.app, "9100001202", "Bilal").await;
    // Asha skips: her phone says goodbye and hangs up. Bilal's "she left"
    // arrives first. Before the fix Bilal paid because Asha was still in the room.
    let room = pair(&t.app, &a, &b).await;
    age_room(&t, &room).await;
    *t.rooms.present.lock().unwrap() = Some(vec![b_id.clone()]);
    call(&t.app, "POST", "/v1/match/leave", Some(&b), Some(json!({ "room_id": room, "reason": "peer_left" }))).await;
    call(&t.app, "POST", "/v1/match/leave", Some(&a), Some(json!({ "room_id": room, "reason": "skip" }))).await;
    assert_eq!(skips_left(&t.app, &b).await, 20, "Bilal didn't skip anyone");
    assert_eq!(skips_left(&t.app, &a).await, 19, "Asha pays once");

    // Chitra's "he left" arrives while Dev's phone is still hanging up: the
    // server waits for him to go rather than charging her.
    let (c, c_id) = adult(&t.app, "9100001203", "Chitra").await;
    let (d, d_id) = adult(&t.app, "9100001204", "Dev").await;
    let room = pair(&t.app, &c, &d).await;
    age_room(&t, &room).await;
    *t.rooms.present.lock().unwrap() = Some(vec![c_id.clone(), d_id.clone()]);
    let rooms = t.rooms.clone();
    tokio::spawn(async move {
        tokio::time::sleep(std::time::Duration::from_millis(700)).await;
        *rooms.present.lock().unwrap() = Some(vec![c_id]);
    });
    call(&t.app, "POST", "/v1/match/leave", Some(&c), Some(json!({ "room_id": room, "reason": "peer_left" }))).await;
    assert_eq!(skips_left(&t.app, &c).await, 20);
    assert_eq!(skips_left(&t.app, &d).await, 19);
    let _ = a_id;
}

#[sqlx::test(migrations = "./migrations")]
async fn r2_a_false_they_left_stops_being_free(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (b, b_id) = adult(&t.app, "9100001301", "Bilal").await;
    // Bilal keeps claiming the other person left while they're still there. The
    // first few are nobody's skip (we can't tell who's lying); after that, his.
    for i in 0..4 {
        let (a, a_id) = adult(&t.app, &format!("91000013{:02}", 10 + i), &format!("Victim{i}")).await;
        *t.rooms.present.lock().unwrap() = Some(vec![a_id.clone(), b_id.clone()]);
        let room = pair(&t.app, &a, &b).await;
        age_room(&t, &room).await;
        call(&t.app, "POST", "/v1/match/leave", Some(&b), Some(json!({ "room_id": room, "reason": "peer_left" }))).await;
        assert_eq!(skips_left(&t.app, &a).await, 20, "the person still there never pays (round {i})");
        assert_eq!(skips_left(&t.app, &b).await, if i < 3 { 20 } else { 19 }, "round {i}");
    }
}

#[sqlx::test(migrations = "./migrations")]
async fn r2_someone_who_never_turns_up_pays_for_it(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, a_id) = adult(&t.app, "9100001401", "Asha").await;
    let (b, _) = adult(&t.app, "9100001402", "Bilal").await;
    // Bilal's modified app takes the match (and Asha's profile) and never joins.
    *t.rooms.present.lock().unwrap() = Some(vec![a_id.clone()]);
    let room = pair(&t.app, &a, &b).await;
    // Asha gives up quickly: nobody pays (his phone might still be connecting).
    call(&t.app, "POST", "/v1/match/leave", Some(&a), Some(json!({ "room_id": room, "reason": "skip" }))).await;
    assert_eq!(skips_left(&t.app, &a).await, 20);
    assert_eq!(skips_left(&t.app, &b).await, 20);
}

#[sqlx::test(migrations = "./migrations")]
async fn r2_a_no_show_after_the_grace_time_is_the_no_shows_skip(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, a_id) = adult(&t.app, "9100001501", "Asha").await;
    let (b, _) = adult(&t.app, "9100001502", "Bilal").await;
    *t.rooms.present.lock().unwrap() = Some(vec![a_id.clone()]);
    let room = pair(&t.app, &a, &b).await;
    age_room(&t, &room).await;
    call(&t.app, "POST", "/v1/match/leave", Some(&a), Some(json!({ "room_id": room, "reason": "skip" }))).await;
    assert_eq!(skips_left(&t.app, &a).await, 20, "Asha waited; it's not her skip");
    assert_eq!(skips_left(&t.app, &b).await, 19);
}

#[sqlx::test(migrations = "./migrations")]
async fn r2_deleting_the_account_doesnt_escape_a_pause(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, _) = adult(&t.app, "9100001601", "Asha").await;
    let (b, b_id) = adult(&t.app, "9100001602", "Bilal").await;
    sqlx::query("UPDATE users SET created_at = now() - interval '3 days' WHERE nickname = 'Asha'").execute(&t.db).await.unwrap();
    let room = pair(&t.app, &a, &b).await;
    call(&t.app, "POST", "/v1/reports", Some(&a), Some(json!({ "room_id": room, "reported_user_id": b_id, "reason": "nudity" }))).await;
    assert_eq!(join(&t.app, &b).await["error"], "paused");
    // Before: delete, sign up again with the same number, and chat at once.
    assert_eq!(call(&t.app, "DELETE", "/v1/me", Some(&b), None).await.0, StatusCode::OK);
    let (s, v) = otp(&t.app, "9100001602").await;
    assert_eq!(s, StatusCode::FORBIDDEN, "{v}");
    assert_eq!(v["error"], "banned");
}

#[sqlx::test(migrations = "./migrations")]
async fn r2_deleting_and_rejoining_doesnt_reset_todays_skips(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, _) = adult(&t.app, "9100001701", "Asha").await;
    assert_eq!(call(&t.app, "DELETE", "/v1/me", Some(&a), None).await.0, StatusCode::OK);
    otp(&t.app, "9100001701").await;
    let (s, v) = verify(&t.app, "9100001701", "123456").await;
    assert_eq!(s, StatusCode::TOO_MANY_REQUESTS, "{v}");
    assert_eq!(v["error"], "recently_deleted");
    // A day later it's fine.
    sqlx::query("UPDATE account_deletions SET deleted_at = now() - interval '25 hours'").execute(&t.db).await.unwrap();
    otp(&t.app, "9100001701").await;
    assert_eq!(verify(&t.app, "9100001701", "123456").await.0, StatusCode::OK);
}

#[sqlx::test(migrations = "./migrations")]
async fn r2_a_new_ipv6_address_per_request_doesnt_reset_the_limit(db: PgPool) {
    let t = build(db, |_| {}, None);
    for i in 0..10 {
        let ip = format!("2001:db8:7:7:{i:x}:1:2:3");
        let (s, v) = call_ip(&t.app, &ip, "POST", "/v1/auth/otp", None, Some(json!({ "phone": format!("91000018{i:02}") }))).await;
        assert_eq!(s, StatusCode::OK, "{v}");
    }
    let (s, v) = call_ip(&t.app, "2001:db8:7:7:ffff:ffff:ffff:ffff", "POST", "/v1/auth/otp", None, Some(json!({ "phone": "9100001899" }))).await;
    assert_eq!(s, StatusCode::TOO_MANY_REQUESTS, "same /64: {v}");
    let (s, _) = call_ip(&t.app, "2001:db8:7:8::1", "POST", "/v1/auth/otp", None, Some(json!({ "phone": "9100001899" }))).await;
    assert_eq!(s, StatusCode::OK, "another customer's /64 is fine");
}

#[sqlx::test(migrations = "./migrations")]
async fn r2_parallel_sign_ups_on_one_phone_stop_at_the_limit(db: PgPool) {
    let t = build(db, |_| {}, None);
    let phones: Vec<String> = (0..8).map(|i| format!("91000019{i:02}")).collect();
    for p in &phones {
        otp(&t.app, p).await;
    }
    let tries = phones.iter().map(|p| {
        let app = t.app.clone();
        let p = p.clone();
        async move {
            call(&app, "POST", "/v1/auth/verify", None, Some(json!({ "phone": p, "code": "123456", "device_id": "one-phone" }))).await
        }
    });
    let results = futures::future::join_all(tries).await;
    let made = results.iter().filter(|(s, _)| *s == StatusCode::OK).count();
    assert_eq!(made, 3, "before the fix 6 of 8 got through: {results:?}");
}

#[sqlx::test(migrations = "./migrations")]
async fn r2_ad_rewards_from_someone_elses_ad_unit_are_refused(db: PgPool) {
    let google = SigningKey::from_slice(&[31u8; 32]).unwrap();
    let mut keys = HashMap::new();
    keys.insert("42".to_string(), *google.verifying_key());
    let t = build(db, |c| c.rewarded_ssv_required = true, Some(StaticSsvKeys(keys)));
    sqlx::query("UPDATE feature_flags SET enabled = true WHERE key = 'rewarded_ads'").execute(&t.db).await.unwrap();
    let (a, a_id) = adult(&t.app, "9100002001", "Asha").await;
    let tag = a_id.replace('-', "");
    // A real Google signature, but for an ad in the attacker's own app.
    let msg = format!("ad_network=1&ad_unit=9999999999&reward_amount=5&reward_item=skips&timestamp=1&transaction_id=tx9&user_id={tag}");
    let (s, v) = call(&t.app, "GET", &format!("/v1/rewards/admob-ssv?{}", signed(&google, &msg)), None, None).await;
    assert_eq!(s, StatusCode::FORBIDDEN, "{v}");
    assert_eq!(skips_left(&t.app, &a).await, 20);
}

#[sqlx::test(migrations = "./migrations")]
async fn r2_the_server_wide_daily_text_cap_holds(db: PgPool) {
    let t = build(db, |c| c.otp_global_per_day = 3, None);
    for i in 0..3 {
        assert_eq!(otp(&t.app, &format!("91000021{i:02}")).await.0, StatusCode::OK);
    }
    let (s, v) = otp(&t.app, "9100002199").await;
    assert_eq!(s, StatusCode::TOO_MANY_REQUESTS, "{v}");
}

#[sqlx::test(migrations = "./migrations")]
async fn r2_a_block_covers_new_accounts_on_the_same_phone(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, a_id) = adult_on(&t.app, "9100002201", "Stalker", "stalker-phone").await;
    let (b, _) = adult(&t.app, "9100002202", "Bilal").await;
    let _ = a;
    call(&t.app, "POST", "/v1/blocks", Some(&b), Some(json!({ "user_id": a_id }))).await;
    // A second number on the same phone.
    let (a2, _) = adult_on(&t.app, "9100002203", "Stalker2", "stalker-phone").await;
    assert_eq!(join(&t.app, &b).await["status"], "waiting");
    assert_eq!(join(&t.app, &a2).await["status"], "waiting", "not matched with the person who blocked them");
}

#[sqlx::test(migrations = "./migrations")]
async fn r2_a_brand_new_account_cant_pause_anyone_with_one_report(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, _) = adult_on(&t.app, "9100002301", "Fresh", "attacker-phone").await;
    let (a2, _) = adult_on(&t.app, "9100002302", "Fresh2", "attacker-phone").await;
    let (b, b_id) = adult(&t.app, "9100002303", "Bilal").await;
    let room = pair(&t.app, &a, &b).await;
    call(&t.app, "POST", "/v1/reports", Some(&a), Some(json!({ "room_id": room, "reported_user_id": b_id, "reason": "nudity",
        "messages": [{ "from": "them", "text": "made up" }], "also_block": false }))).await;
    assert_eq!(join(&t.app, &b).await["status"], "waiting", "a minutes-old account's report waits for a moderator");
    call(&t.app, "POST", "/v1/match/cancel", Some(&b), None).await;
    // Two numbers on one phone count as one reporter, even when one is older.
    sqlx::query("UPDATE users SET created_at = now() - interval '3 days' WHERE nickname = 'Fresh2'").execute(&t.db).await.unwrap();
    let room = pair(&t.app, &a2, &b).await;
    call(&t.app, "POST", "/v1/reports", Some(&a2), Some(json!({ "room_id": room, "reported_user_id": b_id, "reason": "spam", "also_block": false }))).await;
    assert_eq!(join(&t.app, &b).await["status"], "waiting", "one phone, one voice");
}

struct Refunded(Vec<String>);

#[async_trait::async_trait]
impl tapri_server::billing::PurchaseVerifier for Refunded {
    async fn verify(&self, user: uuid::Uuid, product: &str, token: &str) -> Result<tapri_server::billing::Verified, String> {
        DevVerifier { allow: true }.verify(user, product, token).await
    }
    async fn voided(&self, _since: i64) -> Result<Vec<String>, String> {
        Ok(self.0.clone())
    }
}

#[sqlx::test(migrations = "./migrations")]
async fn r2_refunded_purchases_are_taken_back(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, _) = adult(&t.app, "9100002401", "Asha").await;
    let (s, v) = call(&t.app, "POST", "/v1/purchases/verify", Some(&a), Some(json!({ "product_id": "plus_monthly", "purchase_token": "test_sub1" }))).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let (s, v) = call(&t.app, "POST", "/v1/purchases/verify", Some(&a), Some(json!({ "product_id": "coins_150", "purchase_token": "test_coins1" }))).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v["coins"], 150);
    // Asha asks Google for her money back on both.
    let refunds = Refunded(vec!["test_sub1".into(), "test_coins1".into(), "unknown".into()]);
    assert_eq!(tapri_server::billing::take_back_voided(&t.db, &refunds).await.unwrap(), 2);
    assert_eq!(tapri_server::billing::take_back_voided(&t.db, &refunds).await.unwrap(), 0, "each refund once");
    let (_, me) = call(&t.app, "GET", "/v1/me", Some(&a), None).await;
    assert_eq!(me["plus"], false);
    assert_eq!(me["coins"], 0);
    // And the refunded subscription can't be checked again to get Plus back.
    let (s, _) = call(&t.app, "POST", "/v1/purchases/verify", Some(&a), Some(json!({ "product_id": "plus_monthly", "purchase_token": "test_sub1" }))).await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
}

#[sqlx::test(migrations = "./migrations")]
async fn r2_paused_accounts_cant_reach_friends(db: PgPool) {
    let t = build(db, |_| {}, None);
    sqlx::query("UPDATE feature_flags SET enabled = true WHERE key = 'add_friend'").execute(&t.db).await.unwrap();
    let (a, a_id) = adult(&t.app, "9100002501", "Asha").await;
    let (b, b_id) = adult(&t.app, "9100002502", "Bilal").await;
    let room = pair(&t.app, &a, &b).await;
    call(&t.app, "POST", "/v1/friends", Some(&a), Some(json!({ "room_id": room }))).await;
    assert_eq!(call(&t.app, "POST", "/v1/friends", Some(&b), Some(json!({ "room_id": room }))).await.1["status"], "friends");
    sqlx::query("UPDATE users SET status = 'paused' WHERE id = $1::uuid").bind(&b_id).execute(&t.db).await.unwrap();
    let (s, v) = call(&t.app, "POST", &format!("/v1/friends/{a_id}/chat"), Some(&b), None).await;
    assert_eq!(s, StatusCode::FORBIDDEN, "{v}");
    assert_eq!(v["error"], "paused");
    // And blocking a friend takes down your shared room.
    sqlx::query("UPDATE users SET status = 'active' WHERE id = $1::uuid").bind(&b_id).execute(&t.db).await.unwrap();
    call(&t.app, "POST", &format!("/v1/friends/{a_id}/chat"), Some(&b), None).await;
    call(&t.app, "POST", "/v1/blocks", Some(&a), Some(json!({ "user_id": b_id }))).await;
    tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    assert!(t.rooms.calls.lock().unwrap().iter().any(|c| c.starts_with("delete:f_")), "{:?}", t.rooms.calls.lock().unwrap());
}

#[sqlx::test(migrations = "./migrations")]
async fn r2_a_ban_ends_the_chat_theyre_in(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, _) = adult(&t.app, "9100002601", "Asha").await;
    let (b, b_id) = adult(&t.app, "9100002602", "Bilal").await;
    let room = pair(&t.app, &a, &b).await;
    let (_, r) = call(&t.app, "POST", "/v1/reports", Some(&a), Some(json!({ "room_id": room, "reported_user_id": b_id, "reason": "spam", "also_block": false }))).await;
    // A second, live chat for Bilal.
    let (c, _) = adult(&t.app, "9100002603", "Chitra").await;
    pair(&t.app, &c, &b).await;
    let (s, v) = call(&t.app, "POST", &format!("/v1/admin/reports/{}/resolve", r["id"].as_str().unwrap()), Some(ADMIN), Some(json!({ "action": "ban" }))).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(open_rooms(&t, &b_id).await, 0);
}

#[sqlx::test(migrations = "./migrations")]
async fn r2_nul_characters_get_a_clean_error_not_a_crash(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, _) = adult(&t.app, "9100002701", "Asha").await;
    for (path, body) in [
        ("/v1/match/leave", json!({ "room_id": "\u{0}" })),
        ("/v1/grievances", json!({ "contact": "a@b.c", "message": "hello there \u{0} friend" })),
        ("/v1/purchases/verify", json!({ "product_id": "\u{0}", "purchase_token": "x" })),
    ] {
        let (s, v) = call(&t.app, "POST", path, Some(&a), Some(body)).await;
        assert_eq!(s, StatusCode::BAD_REQUEST, "{path}: {v}");
    }
    let res = t.app.clone().oneshot(
        Request::builder().method("POST").uri("/grievance").header("x-forwarded-for", fresh_ip())
            .header("content-type", "application/x-www-form-urlencoded")
            .body(Body::from("contact=a%40b.c&category=other&message=hello%00there%20friend")).unwrap(),
    ).await.unwrap();
    assert_ne!(res.status(), StatusCode::INTERNAL_SERVER_ERROR);
}

#[sqlx::test(migrations = "./migrations")]
async fn r2_the_birth_date_is_written_once_even_in_parallel(db: PgPool) {
    let t = build(db, |_| {}, None);
    otp(&t.app, "9100002801").await;
    let (_, v) = verify(&t.app, "9100002801", "123456").await;
    let tok = v["token"].as_str().unwrap().to_string();
    let writes = ["1990-01-01", "1991-02-02", "1992-03-03", "1993-04-04"].map(|d| {
        let app = t.app.clone();
        let tok = tok.clone();
        async move { call(&app, "PUT", "/v1/me/profile", Some(&tok), Some(json!({ "date_of_birth": d }))).await }
    });
    let results = futures::future::join_all(writes).await;
    assert_eq!(results.iter().filter(|(s, _)| *s == StatusCode::OK).count(), 1, "{results:?}");
}

// =====================================================================
// Round 3.
// =====================================================================

#[sqlx::test(migrations = "./migrations")]
async fn r3_parallel_reports_cant_pass_the_daily_cap(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, _) = adult(&t.app, "9100003001", "Asha").await;
    // Twelve people Asha has chatted with, all reported at the same moment.
    let mut ids = vec![];
    for i in 0..12 {
        let (p, p_id) = adult(&t.app, &format!("91000030{:02}", 10 + i), &format!("Person{i}")).await;
        pair(&t.app, &p, &a).await;
        sqlx::query("UPDATE match_log SET ended_at = now()").execute(&t.db).await.unwrap();
        ids.push(p_id);
    }
    let tries = ids.into_iter().map(|id| {
        let app = t.app.clone();
        let a = a.clone();
        async move { call(&app, "POST", "/v1/reports", Some(&a), Some(json!({ "reported_user_id": id, "reason": "spam", "also_block": false }))).await }
    });
    futures::future::join_all(tries).await;
    let n: (i64,) = sqlx::query_as("SELECT count(*) FROM reports").fetch_one(&t.db).await.unwrap();
    assert!(n.0 <= 10, "{} reports got through", n.0);
}

#[sqlx::test(migrations = "./migrations")]
async fn r3_report_transcripts_are_gone_after_30_days_even_if_unhandled(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, _) = adult(&t.app, "9100003101", "Asha").await;
    let (b, b_id) = adult(&t.app, "9100003102", "Bilal").await;
    let room = pair(&t.app, &a, &b).await;
    call(&t.app, "POST", "/v1/reports", Some(&a), Some(json!({ "room_id": room, "reported_user_id": b_id, "reason": "spam",
        "messages": [{ "from": "them", "text": "hello" }] }))).await;
    sqlx::query("UPDATE reports SET created_at = now() - interval '31 days'").execute(&t.db).await.unwrap();
    tapri_server::run_retention(&t.db).await.unwrap();
    let m: (Option<Value>,) = sqlx::query_as("SELECT messages FROM reports").fetch_one(&t.db).await.unwrap();
    assert!(m.0.is_none());
}

#[sqlx::test(migrations = "./migrations")]
async fn r3_the_privacy_page_says_what_is_really_kept(db: PgPool) {
    let t = build(db, |_| {}, None);
    let res = t.app.clone().oneshot(Request::builder().uri("/privacy").body(Body::empty()).unwrap()).await.unwrap();
    let html = String::from_utf8_lossy(&res.into_body().collect().await.unwrap().to_bytes()).to_string();
    // Before: "a scrambled form of your number", though the number is stored encrypted.
    assert!(html.contains("phone number, encrypted"), "{html}");
    assert!(html.contains("date of birth, encrypted"));
    assert!(html.contains("after 30 days at the latest"));
    assert!(html.contains("When you delete your account"));
}

#[sqlx::test(migrations = "./migrations")]
async fn r3_a_mistyped_negative_boost_price_doesnt_hand_out_coins(db: PgPool) {
    let t = build(db, |_| {}, None);
    sqlx::query("UPDATE feature_flags SET enabled = true, tier = 'free', config = '{\"cost_coins\": -500, \"minutes\": -10}' WHERE key = 'boost'")
        .execute(&t.db)
        .await
        .unwrap();
    let (a, _) = adult(&t.app, "9100003201", "Asha").await;
    let (s, v) = call(&t.app, "POST", "/v1/boost", Some(&a), None).await;
    assert_eq!(s, StatusCode::BAD_REQUEST, "with 0 coins and a price of at least 1, boost is refused: {v}");
    let (_, me) = call(&t.app, "GET", "/v1/me", Some(&a), None).await;
    assert_eq!(me["coins"], 0, "before the fix a negative price added 500 coins");
}

#[sqlx::test(migrations = "./migrations")]
async fn r3_every_moderator_action_is_logged_with_where_it_came_from(db: PgPool) {
    let t = build(db, |_| {}, None);
    let (a, _) = adult(&t.app, "9100003301", "Asha").await;
    let (b, b_id) = adult(&t.app, "9100003302", "Bilal").await;
    let room = pair(&t.app, &a, &b).await;
    let (_, r) = call(&t.app, "POST", "/v1/reports", Some(&a), Some(json!({ "room_id": room, "reported_user_id": b_id, "reason": "spam" }))).await;
    let ip = "198.51.100.77";
    call_ip(&t.app, ip, "GET", "/v1/admin/reports?status=open", Some(ADMIN), None).await;
    call_ip(&t.app, ip, "POST", &format!("/v1/admin/reports/{}/resolve", r["id"].as_str().unwrap()), Some(ADMIN), Some(json!({ "action": "ban", "ban_days": 7 }))).await;
    call_ip(&t.app, ip, "POST", &format!("/v1/admin/users/{b_id}/unban"), Some(ADMIN), None).await;
    call_ip(&t.app, ip, "PATCH", "/v1/admin/flags/boost", Some(ADMIN), Some(json!({ "enabled": true }))).await;
    let rows: Vec<(String, String, Option<String>)> = sqlx::query_as("SELECT action, ip, target FROM admin_audit ORDER BY at").fetch_all(&t.db).await.unwrap();
    let actions: Vec<&str> = rows.iter().map(|r| r.0.as_str()).collect();
    assert_eq!(actions, ["view_reports", "resolve_report", "unban", "update_flag"]);
    assert!(rows.iter().all(|r| r.1 == ip));
    assert_eq!(rows[2].2.as_deref(), Some(b_id.as_str()));
}
