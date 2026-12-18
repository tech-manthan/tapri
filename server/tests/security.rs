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
}

fn build(db: PgPool, tweak: impl FnOnce(&mut Config), ssv: Option<StaticSsvKeys>) -> T {
    let mut cfg = Config::for_tests("unused");
    tweak(&mut cfg);
    let rooms = Arc::new(FakeRoomService::default());
    let mut state = AppState::new(
        db,
        cfg,
        Arc::new(DevOtpSender { code: "123456".into() }),
        rooms.clone(),
        Arc::new(ScriptedBuddy),
        Arc::new(DevVerifier { allow: true }),
    );
    if let Some(k) = ssv {
        state.ssv = Arc::new(k);
    }
    T { app: tapri_server::build_app(state), rooms }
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
async fn parallel_wrong_codes_get_five_tries_in_all(db: PgPool) {
    let t = build(db, |_| {}, None);
    assert_eq!(otp(&t.app, "9100000001").await.0, StatusCode::OK);
    let guesses = (0..25).map(|i| {
        let app = t.app.clone();
        async move { verify(&app, "9100000001", &format!("{:06}", 200000 + i)).await }
    });
    let results = futures::future::join_all(guesses).await;
    let checked = results.iter().filter(|(_, v)| v["error"] == "bad_code").count();
    assert_eq!(checked, 5, "only five guesses may be checked: {results:?}");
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

    // Claiming "they left" while LiveKit still has them in the room.
    let room = pair(&t.app, &a, &c).await;
    let c_id = sqlx_user_id(&t.app, &c).await;
    *t.rooms.present.lock().unwrap() = vec![c_id, a_id.clone()];
    let (_, v) = call(&t.app, "POST", "/v1/match/leave", Some(&a), Some(json!({ "room_id": room, "reason": "peer_left" }))).await;
    assert_eq!(v["skips_left"], 18, "{v}");

    // When they really did leave, it's their skip, not yours.
    *t.rooms.present.lock().unwrap() = vec![];
    let room = pair(&t.app, &a, &d).await;
    call(&t.app, "POST", "/v1/match/leave", Some(&d), Some(json!({ "room_id": room, "reason": "peer_left" }))).await;
    assert_eq!(skips_left(&t.app, &a).await, 17, "the one who left first pays");
    assert_eq!(skips_left(&t.app, &d).await, 20);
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

    let msg = format!("ad_network=1&ad_unit=2&reward_amount=5&reward_item=skips&timestamp=1&transaction_id=tx1&user_id={tag}");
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
