//! Icebreakers, the store (chat skins, profile themes, voice filters), timed
//! events, reconnecting with a skipped match, karma, the verified badge and
//! view-once photo tickets. Each checks its own feature flag.

use axum::body::Bytes;
use axum::extract::{Path, State};
use axum::http::{header, StatusCode};
use axum::response::IntoResponse;
use axum::Json;
use base64::Engine;
use chrono::{DateTime, Duration, Utc};
use serde::Deserialize;
use serde_json::{json, Value};
use uuid::Uuid;

use crate::auth::{flag_subject, ActiveUser, Admin, AuthUser, UserRow};
use crate::error::{AppError, AppJson, AppResult};
use crate::routes::growth::cfg_int;
use crate::routes::matching::{GENERAL_ICEBREAKERS, ICEBREAKERS};
use crate::routes::me::load_user;
use crate::state::AppState;

/// The flag's settings when it's usable for this user, or a 403.
pub(crate) async fn require(state: &AppState, u: &UserRow, key: &str) -> AppResult<Value> {
    let s = flag_subject(state, u).await?;
    let v = state.flags.view(&state.db, key, &s).await?;
    if !v.on {
        return Err(AppError::forbidden("feature_off", "This feature isn't available yet."));
    }
    if v.locked {
        return Err(AppError::forbidden("feature_locked", format!("Locked: {}", v.locked_reason.unwrap_or("unavailable"))));
    }
    Ok(v.config)
}

fn not_paused(u: &UserRow) -> AppResult<()> {
    if u.status == "paused" {
        return Err(AppError::forbidden("paused", "Your account is paused while our safety team checks a report."));
    }
    Ok(())
}

fn today() -> chrono::NaiveDate {
    (Utc::now() + Duration::minutes(330)).date_naive()
}

// ---- Icebreakers ---------------------------------------------------------

/// Every icebreaker with a number. Chats send each other only the number, so
/// nobody can slip their own text in as an "icebreaker".
pub fn icebreaker_list() -> Vec<(usize, &'static str)> {
    ICEBREAKERS.iter().map(|(_, q)| *q).chain(GENERAL_ICEBREAKERS.iter().copied()).enumerate().collect()
}

pub async fn list_icebreakers(State(state): State<AppState>, ActiveUser(u): ActiveUser) -> AppResult<Json<Value>> {
    require(&state, &u, "icebreakers").await?;
    Ok(Json(json!({ "icebreakers": icebreaker_list().into_iter().map(|(id, text)| json!({"id": id, "text": text})).collect::<Vec<_>>() })))
}

// ---- Store ---------------------------------------------------------------

fn kind_flag(kind: &str) -> &'static str {
    if kind == "voice_filter" {
        "voice_filters"
    } else {
        "themes_skins"
    }
}

pub async fn store(State(state): State<AppState>, ActiveUser(u): ActiveUser) -> AppResult<Json<Value>> {
    let s = flag_subject(&state, &u).await?;
    let skins = state.flags.usable(&state.db, "themes_skins", &s).await?;
    let voices = state.flags.usable(&state.db, "voice_filters", &s).await?;
    if !skins && !voices {
        return Err(AppError::forbidden("feature_off", "The store isn't open yet."));
    }
    let rows: Vec<(String, String, String, i32, Value, bool)> = sqlx::query_as(
        "SELECT i.key, i.kind, i.name, i.cost, i.data, (i.cost = 0 OR o.user_id IS NOT NULL)
           FROM store_items i LEFT JOIN user_items o ON o.item_key = i.key AND o.user_id = $1
          ORDER BY i.kind, i.sort",
    )
    .bind(u.id)
    .fetch_all(&state.db)
    .await?;
    let items: Vec<Value> = rows
        .into_iter()
        .filter(|(_, kind, ..)| if kind == "voice_filter" { voices } else { skins })
        .map(|(key, kind, name, cost, data, owned)| json!({"key": key, "kind": kind, "name": name, "cost": cost, "data": data, "owned": owned}))
        .collect();
    Ok(Json(json!({ "coins": u.coins, "items": items, "chat_skin": u.chat_skin, "profile_theme": u.profile_theme })))
}

#[derive(Deserialize)]
pub struct BuyRequest {
    pub key: String,
}

pub async fn buy_item(State(state): State<AppState>, ActiveUser(u): ActiveUser, AppJson(req): AppJson<BuyRequest>) -> AppResult<Json<Value>> {
    let item: Option<(String, i32)> = sqlx::query_as("SELECT kind, cost FROM store_items WHERE key = $1").bind(&req.key).fetch_optional(&state.db).await?;
    let Some((kind, cost)) = item else { return Err(AppError::not_found("No such item.")) };
    require(&state, &u, kind_flag(&kind)).await?;
    let mut tx = state.db.begin().await?;
    // Claim the item first: a second buy in parallel finds it owned and pays nothing.
    let fresh = sqlx::query("INSERT INTO user_items (user_id, item_key) VALUES ($1, $2) ON CONFLICT DO NOTHING")
        .bind(u.id)
        .bind(&req.key)
        .execute(&mut *tx)
        .await?;
    if fresh.rows_affected() == 0 {
        return Err(AppError::bad_request("already_owned", "You already have this."));
    }
    let row: Option<(i32,)> = sqlx::query_as("UPDATE users SET coins = coins - $2 WHERE id = $1 AND coins >= $2 RETURNING coins")
        .bind(u.id)
        .bind(cost)
        .fetch_optional(&mut *tx)
        .await?;
    let Some((balance,)) = row else {
        return Err(AppError::bad_request("not_enough_coins", "You don't have enough coins."));
    };
    if cost > 0 {
        sqlx::query("INSERT INTO coin_ledger (id, user_id, delta, reason, ref) VALUES ($1, $2, $3, 'store', $4)")
            .bind(Uuid::new_v4())
            .bind(u.id)
            .bind(-cost)
            .bind(&req.key)
            .execute(&mut *tx)
            .await?;
    }
    tx.commit().await?;
    Ok(Json(json!({ "owned": req.key, "coins": balance })))
}

#[derive(Deserialize)]
pub struct ActiveRequest {
    pub chat_skin: Option<String>,
    pub profile_theme: Option<String>,
}

/// Pick the skin and theme the other person sees. Only items you own.
pub async fn set_active(State(state): State<AppState>, ActiveUser(u): ActiveUser, AppJson(req): AppJson<ActiveRequest>) -> AppResult<Json<Value>> {
    require(&state, &u, "themes_skins").await?;
    for (key, kind) in [(&req.chat_skin, "skin"), (&req.profile_theme, "theme")] {
        let Some(key) = key else { continue };
        let ok: (i64,) = sqlx::query_as(
            "SELECT count(*) FROM store_items i LEFT JOIN user_items o ON o.item_key = i.key AND o.user_id = $1
              WHERE i.key = $2 AND i.kind = $3 AND (i.cost = 0 OR o.user_id IS NOT NULL)",
        )
        .bind(u.id)
        .bind(key)
        .bind(kind)
        .fetch_one(&state.db)
        .await?;
        if ok.0 == 0 {
            return Err(AppError::bad_request("not_owned", "Buy it first."));
        }
    }
    sqlx::query("UPDATE users SET chat_skin = COALESCE($2, chat_skin), profile_theme = COALESCE($3, profile_theme) WHERE id = $1")
        .bind(u.id)
        .bind(&req.chat_skin)
        .bind(&req.profile_theme)
        .execute(&state.db)
        .await?;
    Ok(Json(json!({ "ok": true })))
}

// ---- Timed events --------------------------------------------------------

pub async fn event_is_live(state: &AppState, id: Uuid) -> AppResult<bool> {
    let n: (i64,) = sqlx::query_as("SELECT count(*) FROM events WHERE id = $1 AND starts_at <= now() AND ends_at > now()")
        .bind(id)
        .fetch_one(&state.db)
        .await?;
    Ok(n.0 > 0)
}

type EventRow = (Uuid, String, String, String, Option<String>, DateTime<Utc>, DateTime<Utc>);

fn event_json(e: &EventRow) -> Value {
    let now = Utc::now();
    json!({"id": e.0, "title": e.1, "blurb": e.2, "emoji": e.3, "interest": e.4, "starts_at": e.5, "ends_at": e.6, "live": e.5 <= now && e.6 > now})
}

pub async fn list_events(State(state): State<AppState>, ActiveUser(u): ActiveUser) -> AppResult<Json<Value>> {
    require(&state, &u, "timed_events").await?;
    let rows: Vec<EventRow> = sqlx::query_as(
        "SELECT id, title, blurb, emoji, interest, starts_at, ends_at FROM events
          WHERE ends_at > now() AND starts_at < now() + interval '7 days' ORDER BY starts_at LIMIT 20",
    )
    .fetch_all(&state.db)
    .await?;
    Ok(Json(json!({ "events": rows.iter().map(event_json).collect::<Vec<_>>() })))
}

#[derive(Deserialize)]
pub struct NewEvent {
    pub title: String,
    #[serde(default)]
    pub blurb: String,
    #[serde(default = "party")]
    pub emoji: String,
    pub interest: Option<String>,
    pub starts_at: DateTime<Utc>,
    pub ends_at: DateTime<Utc>,
}

fn party() -> String {
    "🎉".into()
}

pub async fn admin_create_event(State(state): State<AppState>, admin: Admin, AppJson(e): AppJson<NewEvent>) -> AppResult<Json<Value>> {
    let title = e.title.trim();
    if title.is_empty() || title.chars().count() > 60 || e.blurb.chars().count() > 200 || e.emoji.chars().count() > 8 {
        return Err(AppError::bad_request("bad_event", "Give a title under 60 characters and a short description."));
    }
    if e.ends_at <= e.starts_at || e.ends_at - e.starts_at > Duration::days(7) {
        return Err(AppError::bad_request("bad_event", "An event runs for up to 7 days and must end after it starts."));
    }
    if [title, e.blurb.as_str(), e.emoji.as_str()].iter().any(|t| t.contains('\0')) {
        return Err(AppError::bad_request("bad_event", "Remove the unusual characters."));
    }
    let id = Uuid::new_v4();
    sqlx::query("INSERT INTO events (id, title, blurb, emoji, interest, starts_at, ends_at) VALUES ($1, $2, $3, $4, $5, $6, $7)")
        .bind(id)
        .bind(title)
        .bind(e.blurb.trim())
        .bind(&e.emoji)
        .bind(e.interest.as_deref().map(|s| s.chars().take(40).collect::<String>()))
        .bind(e.starts_at)
        .bind(e.ends_at)
        .execute(&state.db)
        .await?;
    admin.audit(&state, "create_event", Some(id.to_string()), json!({ "title": title })).await;
    Ok(Json(json!({ "id": id })))
}

pub async fn admin_list_events(State(state): State<AppState>, _admin: Admin) -> AppResult<Json<Value>> {
    let rows: Vec<EventRow> = sqlx::query_as(
        "SELECT id, title, blurb, emoji, interest, starts_at, ends_at FROM events WHERE ends_at > now() ORDER BY starts_at LIMIT 100",
    )
    .fetch_all(&state.db)
    .await?;
    Ok(Json(json!({ "events": rows.iter().map(event_json).collect::<Vec<_>>() })))
}

pub async fn admin_delete_event(State(state): State<AppState>, admin: Admin, Path(id): Path<Uuid>) -> AppResult<Json<Value>> {
    sqlx::query("DELETE FROM events WHERE id = $1").bind(id).execute(&state.db).await?;
    admin.audit(&state, "delete_event", Some(id.to_string()), json!({})).await;
    Ok(Json(json!({ "deleted": true })))
}

// ---- Karma ---------------------------------------------------------------

/// A chat that lasted and didn't end in a report or block earns both people
/// a point of karma, up to a few a day and never above 100.
pub async fn karma_for_chat(state: &AppState, a: Uuid, b: Uuid, secs: i64) -> AppResult<()> {
    let Some(f) = state.flags.get(&state.db, "karma_score").await? else { return Ok(()) };
    if !f.enabled {
        return Ok(());
    }
    let min = i64::from(cfg_int(&f.config, "min_chat_seconds", 120, 0, 86_400));
    let max = cfg_int(&f.config, "max_per_day", 5, 0, 100);
    if secs < min || max == 0 {
        return Ok(());
    }
    for who in [a, b] {
        let claimed = sqlx::query(
            "INSERT INTO daily_usage (user_id, day, skips, rewarded_skips, karma_gained) VALUES ($1, $2, 0, 0, 1)
             ON CONFLICT (user_id, day) DO UPDATE SET karma_gained = daily_usage.karma_gained + 1
             WHERE daily_usage.karma_gained < $3",
        )
        .bind(who)
        .bind(today())
        .bind(max)
        .execute(&state.db)
        .await?;
        if claimed.rows_affected() == 1 {
            sqlx::query("UPDATE users SET karma = LEAST(karma + 1, 100) WHERE id = $1 AND status = 'active'").bind(who).execute(&state.db).await?;
        }
    }
    Ok(())
}

// ---- Reconnect -----------------------------------------------------------

/// Chats that ended in the last few minutes, which you could ask to reopen.
pub async fn list_reconnect(State(state): State<AppState>, ActiveUser(u): ActiveUser) -> AppResult<Json<Value>> {
    let cfg = require(&state, &u, "reconnect").await?;
    let window = cfg_int(&cfg, "window_minutes", 10, 1, 60);
    let rows: Vec<(String, Uuid, Option<String>, Option<String>, DateTime<Utc>, bool, bool)> = sqlx::query_as(
        "SELECT m.room_id, p.id, p.nickname, p.avatar, m.ended_at,
                EXISTS (SELECT 1 FROM reconnect_requests r WHERE r.room_id = m.room_id AND r.from_user = $1),
                EXISTS (SELECT 1 FROM reconnect_requests r WHERE r.room_id = m.room_id AND r.from_user = p.id)
           FROM match_log m JOIN users p ON p.id = CASE WHEN m.user_a = $1 THEN m.user_b ELSE m.user_a END
          WHERE (m.user_a = $1 OR m.user_b = $1) AND m.ended_at > now() - make_interval(mins => $2)
            AND m.end_reason NOT IN ('report', 'block', 'paused', 'banned')
            AND p.status = 'active'
            AND NOT EXISTS (SELECT 1 FROM blocks WHERE (blocker = $1 AND blocked = p.id) OR (blocker = p.id AND blocked = $1))
          ORDER BY m.ended_at DESC LIMIT 10",
    )
    .bind(u.id)
    .bind(window)
    .fetch_all(&state.db)
    .await?;
    Ok(Json(json!({
        "cost_coins": cfg_int(&cfg, "cost_coins", 20, 0, 10_000),
        "chats": rows.into_iter().map(|(room, _, nick, avatar, ended, mine, theirs)| json!({
            "room_id": room, "nickname": nick.unwrap_or_else(|| "Someone".into()), "avatar": avatar,
            "ended_at": ended, "i_asked": mine, "they_asked": theirs,
        })).collect::<Vec<_>>()
    })))
}

#[derive(Deserialize)]
pub struct ReconnectRequest {
    pub room_id: String,
}

/// Ask to reopen a chat. When both have asked, both pay and a new chat opens.
pub async fn request_reconnect(State(state): State<AppState>, ActiveUser(u): ActiveUser, AppJson(req): AppJson<ReconnectRequest>) -> AppResult<Json<Value>> {
    not_paused(&u)?;
    let cfg = require(&state, &u, "reconnect").await?;
    let window = cfg_int(&cfg, "window_minutes", 10, 1, 60);
    let cost = cfg_int(&cfg, "cost_coins", 20, 0, 10_000);
    let max = i64::from(cfg_int(&cfg, "max_per_day", 5, 0, 100));
    let row: Option<(Uuid, Uuid)> = sqlx::query_as(
        "SELECT user_a, user_b FROM match_log WHERE room_id = $1 AND ended_at > now() - make_interval(mins => $2)
           AND end_reason NOT IN ('report', 'block', 'paused', 'banned')",
    )
    .bind(&req.room_id)
    .bind(window)
    .fetch_optional(&state.db)
    .await?;
    let Some((a, b)) = row.filter(|(a, b)| *a == u.id || *b == u.id) else {
        return Err(AppError::not_found("That chat can't be reopened."));
    };
    let other = if a == u.id { b } else { a };
    let blocked: (i64,) = sqlx::query_as(
        "SELECT (SELECT count(*) FROM blocks WHERE (blocker = $1 AND blocked = $2) OR (blocker = $2 AND blocked = $1))
              + (SELECT count(*) FROM reports WHERE (reporter = $1 AND reported = $2) OR (reporter = $2 AND reported = $1))",
    )
    .bind(u.id)
    .bind(other)
    .fetch_one(&state.db)
    .await?;
    if blocked.0 > 0 {
        return Err(AppError::not_found("That chat can't be reopened."));
    }
    if u.coins < cost {
        return Err(AppError::bad_request("not_enough_coins", format!("Reconnecting costs {cost} coins.")));
    }
    let asked_today: (i64,) = sqlx::query_as("SELECT count(*) FROM reconnect_requests WHERE from_user = $1 AND created_at > now() - interval '24 hours'")
        .bind(u.id)
        .fetch_one(&state.db)
        .await?;
    if asked_today.0 >= max {
        return Err(AppError::too_many("reconnect_limit", "That's all the reconnects for today.", None));
    }
    sqlx::query("INSERT INTO reconnect_requests (room_id, from_user, to_user) VALUES ($1, $2, $3) ON CONFLICT DO NOTHING")
        .bind(&req.room_id)
        .bind(u.id)
        .bind(other)
        .execute(&state.db)
        .await?;
    // Take both requests in one statement, so only one of two people asking
    // at the same moment opens the chat.
    let taken = sqlx::query(
        "DELETE FROM reconnect_requests WHERE room_id = $1
           AND (SELECT count(*) FROM reconnect_requests WHERE room_id = $1) = 2",
    )
    .bind(&req.room_id)
    .execute(&state.db)
    .await?;
    if taken.rows_affected() != 2 {
        return Ok(Json(json!({ "status": "asked" })));
    }
    let busy: (i64,) = sqlx::query_as("SELECT count(*) FROM match_log WHERE (user_a = ANY($1) OR user_b = ANY($1)) AND ended_at IS NULL")
        .bind(vec![u.id, other])
        .fetch_one(&state.db)
        .await?;
    let peer = load_user(&state, other).await?;
    if busy.0 > 0 || peer.status != "active" {
        return Ok(Json(json!({ "status": "busy", "message": "They're in another chat. Try again in a bit." })));
    }
    // Both pay, or neither does.
    let mut tx = state.db.begin().await?;
    let paid = sqlx::query("UPDATE users SET coins = coins - $2 WHERE id = ANY($1) AND coins >= $2")
        .bind(vec![u.id, other])
        .bind(cost)
        .execute(&mut *tx)
        .await?;
    if paid.rows_affected() != 2 {
        return Ok(Json(json!({ "status": "needs_coins", "message": "One of you doesn't have enough coins." })));
    }
    for who in [u.id, other] {
        sqlx::query("INSERT INTO coin_ledger (id, user_id, delta, reason, ref) VALUES ($1, $2, $3, 'reconnect', $4)")
            .bind(Uuid::new_v4())
            .bind(who)
            .bind(-cost)
            .bind(&req.room_id)
            .execute(&mut *tx)
            .await?;
    }
    tx.commit().await?;
    let me = load_user(&state, u.id).await?;
    let (mine, theirs) = crate::routes::matching::open_room(&state, &me, &peer, "text").await?;
    sqlx::query("UPDATE match_log SET reconnect_of = $2 WHERE room_id = $1").bind(&mine.room_id).bind(&req.room_id).execute(&state.db).await?;
    state.mailbox.put(other, theirs);
    let mut out = serde_json::to_value(mine).expect("json");
    out["status"] = json!("matched");
    Ok(Json(out))
}

// ---- Verified badge ------------------------------------------------------

const GESTURES: &[&str] = &[
    "Hold up two fingers next to your face",
    "Touch your nose with one finger",
    "Give a thumbs up next to your chin",
    "Put one hand on top of your head",
    "Cover one eye with your hand",
    "Show an open palm next to your cheek",
];
/// Largest selfie we accept, after base64 decoding.
pub const MAX_SELFIE: usize = 180 * 1024;

pub async fn verify_status(State(state): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<Value>> {
    let row: Option<(Uuid, String, String)> =
        sqlx::query_as("SELECT id, gesture, status FROM verification_requests WHERE user_id = $1 ORDER BY created_at DESC LIMIT 1")
            .bind(u.id)
            .fetch_optional(&state.db)
            .await?;
    Ok(Json(json!({
        "verified": u.verified,
        "request": row.map(|(id, g, s)| json!({"id": id, "gesture": g, "status": s})),
    })))
}

pub async fn verify_start(State(state): State<AppState>, ActiveUser(u): ActiveUser) -> AppResult<Json<Value>> {
    require(&state, &u, "verified_badge").await?;
    if u.verified {
        return Err(AppError::bad_request("already_verified", "You're already verified."));
    }
    let open: Option<(Uuid, String, String)> =
        sqlx::query_as("SELECT id, gesture, status FROM verification_requests WHERE user_id = $1 AND status IN ('started', 'pending')")
            .bind(u.id)
            .fetch_optional(&state.db)
            .await?;
    if let Some((id, g, s)) = open {
        return Ok(Json(json!({ "id": id, "gesture": g, "status": s })));
    }
    let tries: (i64,) = sqlx::query_as("SELECT count(*) FROM verification_requests WHERE user_id = $1 AND created_at > now() - interval '24 hours'")
        .bind(u.id)
        .fetch_one(&state.db)
        .await?;
    if tries.0 >= 3 {
        return Err(AppError::too_many("verify_limit", "Try again tomorrow.", None));
    }
    let gesture = GESTURES[(Uuid::new_v4().as_u128() % GESTURES.len() as u128) as usize];
    let id = Uuid::new_v4();
    sqlx::query("INSERT INTO verification_requests (id, user_id, gesture, status) VALUES ($1, $2, $3, 'started')")
        .bind(id)
        .bind(u.id)
        .bind(gesture)
        .execute(&state.db)
        .await?;
    Ok(Json(json!({ "id": id, "gesture": gesture, "status": "started" })))
}

#[derive(Deserialize)]
pub struct SelfieRequest {
    pub jpeg_base64: String,
}

pub async fn verify_photo(
    State(state): State<AppState>,
    ActiveUser(u): ActiveUser,
    Path(id): Path<Uuid>,
    AppJson(req): AppJson<SelfieRequest>,
) -> AppResult<Json<Value>> {
    require(&state, &u, "verified_badge").await?;
    if req.jpeg_base64.len() > MAX_SELFIE * 4 / 3 + 8 {
        return Err(AppError::bad_request("too_big", "That photo is too big."));
    }
    let bytes = base64::engine::general_purpose::STANDARD.decode(req.jpeg_base64.trim()).map_err(|_| AppError::bad_request("bad_photo", "That isn't a photo."))?;
    if bytes.len() > MAX_SELFIE || bytes.len() < 1024 || !bytes.starts_with(&[0xFF, 0xD8, 0xFF]) {
        return Err(AppError::bad_request("bad_photo", "Send a JPEG photo."));
    }
    let sealed = state.crypto.encrypt_bytes(&bytes);
    let done = sqlx::query("UPDATE verification_requests SET photo = $3, status = 'pending' WHERE id = $1 AND user_id = $2 AND status = 'started'")
        .bind(id)
        .bind(u.id)
        .bind(sealed)
        .execute(&state.db)
        .await?;
    if done.rows_affected() == 0 {
        return Err(AppError::not_found("Start again."));
    }
    Ok(Json(json!({ "status": "pending" })))
}

pub async fn admin_list_verifications(State(state): State<AppState>, admin: Admin) -> AppResult<Json<Value>> {
    let rows: Vec<(Uuid, Uuid, Option<String>, String, DateTime<Utc>)> = sqlx::query_as(
        "SELECT v.id, v.user_id, u.nickname, v.gesture, v.created_at FROM verification_requests v JOIN users u ON u.id = v.user_id
          WHERE v.status = 'pending' ORDER BY v.created_at LIMIT 100",
    )
    .fetch_all(&state.db)
    .await?;
    admin.audit(&state, "view_verifications", None, json!({ "count": rows.len() })).await;
    Ok(Json(json!({
        "requests": rows.into_iter().map(|(id, user, nick, g, at)| json!({"id": id, "user_id": user, "nickname": nick, "gesture": g, "at": at})).collect::<Vec<_>>()
    })))
}

pub async fn admin_verification_photo(State(state): State<AppState>, admin: Admin, Path(id): Path<Uuid>) -> AppResult<impl IntoResponse> {
    let row: Option<(Option<Vec<u8>>,)> = sqlx::query_as("SELECT photo FROM verification_requests WHERE id = $1 AND status = 'pending'")
        .bind(id)
        .fetch_optional(&state.db)
        .await?;
    let photo = row.and_then(|r| r.0).and_then(|p| state.crypto.decrypt_bytes(&p)).ok_or_else(|| AppError::not_found("No photo."))?;
    admin.audit(&state, "view_selfie", Some(id.to_string()), json!({})).await;
    Ok((StatusCode::OK, [(header::CONTENT_TYPE, "image/jpeg"), (header::CACHE_CONTROL, "no-store")], Bytes::from(photo)))
}

#[derive(Deserialize)]
pub struct Decision {
    pub approve: bool,
}

pub async fn admin_decide_verification(State(state): State<AppState>, admin: Admin, Path(id): Path<Uuid>, AppJson(d): AppJson<Decision>) -> AppResult<Json<Value>> {
    // The photo is deleted the moment it's decided, either way.
    let row: Option<(Uuid,)> = sqlx::query_as(
        "UPDATE verification_requests SET status = $2, photo = NULL, decided_at = now() WHERE id = $1 AND status = 'pending' RETURNING user_id",
    )
    .bind(id)
    .bind(if d.approve { "approved" } else { "rejected" })
    .fetch_optional(&state.db)
    .await?;
    let Some((user,)) = row else { return Err(AppError::not_found("Already decided.")) };
    if d.approve {
        sqlx::query("UPDATE users SET verified = TRUE WHERE id = $1").bind(user).execute(&state.db).await?;
    }
    admin.audit(&state, "decide_verification", Some(id.to_string()), json!({ "approve": d.approve })).await;
    Ok(Json(json!({ "ok": true })))
}

// ---- View-once photos ----------------------------------------------------

#[derive(Deserialize)]
pub struct PhotoTicketRequest {
    pub room_id: String,
}

/// Before a phone sends a view-once photo, it asks here. The server tells
/// the other phone, as the server, that one photo with this id may come. The
/// other phone drops any photo it wasn't told about, so a modified app can't
/// send photos the flag, the limits or the safety locks don't allow. The
/// photo itself goes phone to phone and never reaches this server.
pub async fn photo_ticket(State(state): State<AppState>, ActiveUser(u): ActiveUser, AppJson(req): AppJson<PhotoTicketRequest>) -> AppResult<Json<Value>> {
    not_paused(&u)?;
    let cfg = require(&state, &u, "view_once_photos").await?;
    let per_day = i64::from(cfg_int(&cfg, "per_day", 10, 0, 100));
    let pair: Option<(Uuid, Uuid, i64)> = sqlx::query_as(
        "SELECT user_a, user_b, extract(epoch FROM now() - started_at)::bigint FROM match_log WHERE room_id = $1 AND ended_at IS NULL",
    )
    .bind(&req.room_id)
    .fetch_optional(&state.db)
    .await?;
    let Some((a, b, age)) = pair.filter(|(a, b, _)| *a == u.id || *b == u.id) else {
        return Err(AppError::not_found("That chat has ended."));
    };
    // No photos in the first minute of a chat with a stranger.
    if age < 60 {
        return Err(AppError::bad_request("too_soon", "Chat for a minute before sending a photo."));
    }
    let other = if a == u.id { b } else { a };
    let mut tx = state.db.begin().await?;
    sqlx::query("SELECT id FROM users WHERE id = $1 FOR UPDATE").bind(u.id).fetch_one(&mut *tx).await?;
    let sent: (i64,) = sqlx::query_as("SELECT count(*) FROM photo_log WHERE from_user = $1 AND created_at > now() - interval '24 hours'")
        .bind(u.id)
        .fetch_one(&mut *tx)
        .await?;
    if sent.0 >= per_day {
        return Err(AppError::too_many("photo_limit", "That's all the photos for today.", None));
    }
    let pid = Uuid::new_v4();
    sqlx::query("INSERT INTO photo_log (id, room_id, from_user, to_user) VALUES ($1, $2, $3, $4)")
        .bind(pid)
        .bind(&req.room_id)
        .bind(u.id)
        .bind(other)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    let notice = json!({ "t": "photo_ok", "pid": pid, "from": u.id, "seconds": cfg_int(&cfg, "seconds", 10, 3, 30) });
    state
        .rooms
        .send_data(&req.room_id, notice.to_string().as_bytes(), "srv", &[other.to_string()])
        .await
        .map_err(|e| {
            tracing::warn!(error = %e, "photo notice failed");
            AppError::new(StatusCode::SERVICE_UNAVAILABLE, "rtc_down", "Couldn't send that right now.")
        })?;
    Ok(Json(json!({ "pid": pid, "seconds": cfg_int(&cfg, "seconds", 10, 3, 30) })))
}
