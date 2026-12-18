//! Phase 2 to 4 features: rewarded skips, Plus and coin purchases, streaks,
//! the AI buddy, friends, gifts and boost. Each one checks its flag.

use axum::extract::{Path, State};
use axum::Json;
use chrono::{Duration, Utc};
use serde::Deserialize;
use serde_json::{json, Value};
use uuid::Uuid;

use crate::auth::{flag_subject, ActiveUser, UserRow};
use crate::billing::Verified;
use crate::buddy::BuddyTurn;
use crate::error::{AppError, AppResult};
use crate::routes::matching::{add_usage, skips_left};
use crate::routes::me::load_user;
use crate::state::AppState;

async fn require(state: &AppState, u: &UserRow, key: &str) -> AppResult<serde_json::Value> {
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

async fn change_coins(state: &AppState, user: Uuid, delta: i32, reason: &str, r#ref: Option<&str>) -> AppResult<i32> {
    let mut tx = state.db.begin().await?;
    let row: Option<(i32,)> = sqlx::query_as("UPDATE users SET coins = coins + $2 WHERE id = $1 AND coins + $2 >= 0 RETURNING coins")
        .bind(user)
        .bind(delta)
        .fetch_optional(&mut *tx)
        .await?;
    let Some((balance,)) = row else {
        return Err(AppError::bad_request("not_enough_coins", "You don't have enough coins."));
    };
    sqlx::query("INSERT INTO coin_ledger (id, user_id, delta, reason, ref) VALUES ($1, $2, $3, $4, $5)")
        .bind(Uuid::new_v4())
        .bind(user)
        .bind(delta)
        .bind(reason)
        .bind(r#ref)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(balance)
}

/// The app calls this after AdMob reports the rewarded ad was watched.
/// For stronger checks, switch to AdMob server-side verification callbacks.
pub async fn claim_rewarded_skips(State(state): State<AppState>, ActiveUser(u): ActiveUser) -> AppResult<Json<Value>> {
    let cfg = require(&state, &u, "rewarded_ads").await?;
    let per_ad = cfg.get("skips_per_ad").and_then(|v| v.as_i64()).unwrap_or(5) as i32;
    let max = cfg.get("max_per_day").and_then(|v| v.as_i64()).unwrap_or(4) as i32;
    let today = (Utc::now() + Duration::minutes(330)).date_naive();
    let got: Option<(i32,)> = sqlx::query_as("SELECT rewarded_skips FROM daily_usage WHERE user_id = $1 AND day = $2")
        .bind(u.id)
        .bind(today)
        .fetch_optional(&state.db)
        .await?;
    if got.map(|g| g.0).unwrap_or(0) >= per_ad * max {
        return Err(AppError::too_many("ad_limit", "That's all the free skips from ads for today.", None));
    }
    add_usage(&state, u.id, 0, per_ad).await?;
    Ok(Json(json!({ "added": per_ad, "skips_left": skips_left(&state, &u).await? })))
}

pub async fn claim_streak(State(state): State<AppState>, ActiveUser(u): ActiveUser) -> AppResult<Json<Value>> {
    let cfg = require(&state, &u, "daily_streaks").await?;
    let per_day = cfg.get("coins_per_day").and_then(|v| v.as_i64()).unwrap_or(10) as i32;
    let today = (Utc::now() + Duration::minutes(330)).date_naive();
    let row: (i32, Option<chrono::NaiveDate>) = sqlx::query_as("SELECT streak_days, streak_last FROM users WHERE id = $1")
        .bind(u.id)
        .fetch_one(&state.db)
        .await?;
    if row.1 == Some(today) {
        return Err(AppError::bad_request("already_claimed", "Come back tomorrow for your next reward."));
    }
    let days = if row.1 == Some(today - Duration::days(1)) { row.0 + 1 } else { 1 };
    sqlx::query("UPDATE users SET streak_days = $2, streak_last = $3 WHERE id = $1")
        .bind(u.id)
        .bind(days)
        .bind(today)
        .execute(&state.db)
        .await?;
    let coins = change_coins(&state, u.id, per_day, "streak", None).await?;
    Ok(Json(json!({ "streak_days": days, "coins_added": per_day, "coins": coins })))
}

#[derive(Deserialize)]
pub struct BuddyRequest {
    pub history: Vec<BuddyTurn>,
}

pub async fn buddy_reply(
    State(state): State<AppState>,
    ActiveUser(u): ActiveUser,
    Json(req): Json<BuddyRequest>,
) -> AppResult<Json<Value>> {
    require(&state, &u, "ai_buddy").await?;
    if !state.limiter.check(&format!("buddy:{}", u.id), 30, std::time::Duration::from_secs(60)) {
        return Err(AppError::too_many("slow_down", "Slow down a little.", Some(30)));
    }
    let history: Vec<BuddyTurn> = req.history.into_iter().rev().take(20).rev().collect();
    let text = state.buddy.reply(&history).await.map_err(|e| {
        tracing::warn!(error = %e, "buddy failed");
        AppError::internal("Tapri Buddy is taking a break.")
    })?;
    Ok(Json(json!({ "from": "buddy", "is_ai": true, "text": text })))
}

#[derive(Deserialize)]
pub struct PurchaseRequest {
    pub product_id: String,
    pub purchase_token: String,
}

pub async fn verify_purchase(
    State(state): State<AppState>,
    ActiveUser(u): ActiveUser,
    Json(req): Json<PurchaseRequest>,
) -> AppResult<Json<Value>> {
    let seen: (i64,) = sqlx::query_as("SELECT count(*) FROM purchases WHERE purchase_token = $1")
        .bind(&req.purchase_token)
        .fetch_one(&state.db)
        .await?;
    if seen.0 > 0 {
        return Err(AppError::bad_request("already_used", "This purchase was already added."));
    }
    let verified = state
        .billing
        .verify(u.id, &req.product_id, &req.purchase_token)
        .await
        .map_err(|e| AppError::bad_request("purchase_invalid", e))?;
    sqlx::query("INSERT INTO purchases (id, user_id, product_id, purchase_token) VALUES ($1, $2, $3, $4)")
        .bind(Uuid::new_v4())
        .bind(u.id)
        .bind(&req.product_id)
        .bind(&req.purchase_token)
        .execute(&state.db)
        .await?;
    match verified {
        Verified::Subscription { expires_at } => {
            sqlx::query("UPDATE users SET tier = 'plus', plus_until = GREATEST(COALESCE(plus_until, now()), $2) WHERE id = $1")
                .bind(u.id)
                .bind(expires_at)
                .execute(&state.db)
                .await?;
        }
        Verified::Coins { amount } => {
            change_coins(&state, u.id, amount, "purchase", Some(&req.product_id)).await?;
        }
    }
    let me = load_user(&state, u.id).await?;
    Ok(Json(json!({ "plus": me.is_plus(), "plus_until": me.plus_until, "coins": me.coins })))
}

pub async fn list_gifts(State(state): State<AppState>, ActiveUser(u): ActiveUser) -> AppResult<Json<Value>> {
    require(&state, &u, "gifts_coins").await?;
    let rows: Vec<(String, String, String, i32)> = sqlx::query_as("SELECT key, name, emoji, cost FROM gifts ORDER BY cost")
        .fetch_all(&state.db)
        .await?;
    Ok(Json(json!({
        "coins": u.coins,
        "gifts": rows.into_iter().map(|(k, n, e, c)| json!({"key": k, "name": n, "emoji": e, "cost": c})).collect::<Vec<_>>()
    })))
}

#[derive(Deserialize)]
pub struct GiftRequest {
    pub room_id: String,
    pub gift_key: String,
}

/// Send a gift to the person in the current chat. The app also shows it in the chat.
pub async fn send_gift(
    State(state): State<AppState>,
    ActiveUser(u): ActiveUser,
    Json(req): Json<GiftRequest>,
) -> AppResult<Json<Value>> {
    require(&state, &u, "gifts_coins").await?;
    let peer: Option<(Uuid, Uuid)> = sqlx::query_as("SELECT user_a, user_b FROM match_log WHERE room_id = $1 AND ended_at IS NULL")
        .bind(&req.room_id)
        .fetch_optional(&state.db)
        .await?;
    let Some((a, b)) = peer.filter(|(a, b)| *a == u.id || *b == u.id) else {
        return Err(AppError::not_found("That chat has ended."));
    };
    let to = if a == u.id { b } else { a };
    let gift: Option<(String, i32)> = sqlx::query_as("SELECT name, cost FROM gifts WHERE key = $1")
        .bind(&req.gift_key)
        .fetch_optional(&state.db)
        .await?;
    let Some((name, cost)) = gift else { return Err(AppError::not_found("No such gift.")) };
    // Coins, ledger and gift log move together or not at all.
    let mut tx = state.db.begin().await?;
    let row: Option<(i32,)> = sqlx::query_as("UPDATE users SET coins = coins - $2 WHERE id = $1 AND coins >= $2 RETURNING coins")
        .bind(u.id)
        .bind(cost)
        .fetch_optional(&mut *tx)
        .await?;
    let Some((balance,)) = row else {
        return Err(AppError::bad_request("not_enough_coins", "You don't have enough coins."));
    };
    sqlx::query("INSERT INTO coin_ledger (id, user_id, delta, reason, ref) VALUES ($1, $2, $3, 'gift', $4)")
        .bind(Uuid::new_v4())
        .bind(u.id)
        .bind(-cost)
        .bind(&req.gift_key)
        .execute(&mut *tx)
        .await?;
    sqlx::query("INSERT INTO gift_log (id, from_user, to_user, gift_key, room_id) VALUES ($1, $2, $3, $4, $5)")
        .bind(Uuid::new_v4())
        .bind(u.id)
        .bind(to)
        .bind(&req.gift_key)
        .bind(&req.room_id)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(Json(json!({ "sent": name, "coins": balance })))
}

pub async fn buy_boost(State(state): State<AppState>, ActiveUser(u): ActiveUser) -> AppResult<Json<Value>> {
    let cfg = require(&state, &u, "boost").await?;
    let cost = cfg.get("cost_coins").and_then(|v| v.as_i64()).unwrap_or(50) as i32;
    let minutes = cfg.get("minutes").and_then(|v| v.as_i64()).unwrap_or(30);
    let balance = change_coins(&state, u.id, -cost, "boost", None).await?;
    let until = Utc::now() + Duration::minutes(minutes);
    sqlx::query("UPDATE users SET boost_until = $2 WHERE id = $1").bind(u.id).bind(until).execute(&state.db).await?;
    Ok(Json(json!({ "boost_until": until, "coins": balance })))
}

#[derive(Deserialize)]
pub struct FriendRequest {
    pub room_id: String,
}

/// Ask to stay friends with the person in this chat. Both must ask.
pub async fn request_friend(
    State(state): State<AppState>,
    ActiveUser(u): ActiveUser,
    Json(req): Json<FriendRequest>,
) -> AppResult<Json<Value>> {
    require(&state, &u, "add_friend").await?;
    let pair: Option<(Uuid, Uuid)> = sqlx::query_as(
        "SELECT user_a, user_b FROM match_log WHERE room_id = $1 AND started_at > now() - interval '1 day'",
    )
    .bind(&req.room_id)
    .fetch_optional(&state.db)
    .await?;
    let Some((a, b)) = pair.filter(|(a, b)| *a == u.id || *b == u.id) else {
        return Err(AppError::not_found("That chat has ended."));
    };
    let other = if a == u.id { b } else { a };
    let blocked: (i64,) = sqlx::query_as("SELECT count(*) FROM blocks WHERE (blocker = $1 AND blocked = $2) OR (blocker = $2 AND blocked = $1)")
        .bind(u.id)
        .bind(other)
        .fetch_one(&state.db)
        .await?;
    if blocked.0 > 0 {
        return Err(AppError::not_found("That chat has ended."));
    }
    let theirs: (i64,) = sqlx::query_as("SELECT count(*) FROM friend_requests WHERE from_user = $1 AND to_user = $2")
        .bind(other)
        .bind(u.id)
        .fetch_one(&state.db)
        .await?;
    if theirs.0 > 0 {
        let (x, y) = if u.id < other { (u.id, other) } else { (other, u.id) };
        sqlx::query("INSERT INTO friends (user_a, user_b) VALUES ($1, $2) ON CONFLICT DO NOTHING").bind(x).bind(y).execute(&state.db).await?;
        sqlx::query("DELETE FROM friend_requests WHERE (from_user = $1 AND to_user = $2) OR (from_user = $2 AND to_user = $1)")
            .bind(u.id)
            .bind(other)
            .execute(&state.db)
            .await?;
        return Ok(Json(json!({ "status": "friends" })));
    }
    sqlx::query("INSERT INTO friend_requests (from_user, to_user, room_id) VALUES ($1, $2, $3) ON CONFLICT DO NOTHING")
        .bind(u.id)
        .bind(other)
        .bind(&req.room_id)
        .execute(&state.db)
        .await?;
    Ok(Json(json!({ "status": "requested" })))
}

pub async fn list_friends(State(state): State<AppState>, ActiveUser(u): ActiveUser) -> AppResult<Json<Value>> {
    require(&state, &u, "add_friend").await?;
    let rows: Vec<(Uuid, Option<String>, Option<String>, bool)> = sqlx::query_as(
        "SELECT u.id, u.nickname, u.avatar, u.verified FROM friends f
           JOIN users u ON u.id = CASE WHEN f.user_a = $1 THEN f.user_b ELSE f.user_a END
         WHERE (f.user_a = $1 OR f.user_b = $1) AND u.status IN ('active', 'paused')
         ORDER BY f.created_at DESC",
    )
    .bind(u.id)
    .fetch_all(&state.db)
    .await?;
    let online = |id: &Uuid| state.matcher.touch(*id).is_some();
    Ok(Json(json!({
        "friends": rows.iter().map(|(id, n, a, v)| json!({"id": id, "nickname": n, "avatar": a, "verified": v, "waiting": online(id)})).collect::<Vec<_>>()
    })))
}

pub async fn remove_friend(
    State(state): State<AppState>,
    ActiveUser(u): ActiveUser,
    Path(other): Path<Uuid>,
) -> AppResult<Json<Value>> {
    let (x, y) = if u.id < other { (u.id, other) } else { (other, u.id) };
    sqlx::query("DELETE FROM friends WHERE user_a = $1 AND user_b = $2").bind(x).bind(y).execute(&state.db).await?;
    Ok(Json(json!({ "removed": true })))
}

/// Open a private room with a friend (both must be friends). Text only.
pub async fn chat_with_friend(
    State(state): State<AppState>,
    ActiveUser(u): ActiveUser,
    Path(other): Path<Uuid>,
) -> AppResult<Json<Value>> {
    require(&state, &u, "add_friend").await?;
    let (x, y) = if u.id < other { (u.id, other) } else { (other, u.id) };
    let ok: (i64,) = sqlx::query_as("SELECT count(*) FROM friends WHERE user_a = $1 AND user_b = $2").bind(x).bind(y).fetch_one(&state.db).await?;
    if ok.0 == 0 {
        return Err(AppError::not_found("Not friends."));
    }
    // Stable room per pair so both phones meet in the same room.
    let room = format!("f_{}_{}", x.simple(), y.simple());
    let _ = state.rooms.create_room(&room, 2).await;
    let token = state.minter.join_token(&room, &u.id.to_string(), u.nickname.as_deref().unwrap_or("Someone"), false);
    Ok(Json(json!({ "room_id": room, "livekit_url": state.cfg.livekit_ws_url, "token": token })))
}
