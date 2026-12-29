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
use crate::error::{AppError, AppJson, AppResult};
use crate::routes::matching::skips_left;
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

/// A whole number from a flag's settings, kept in a sane range. An admin typo
/// (a negative boost price, a huge reward) can't hand out coins or overflow.
pub fn cfg_int(cfg: &Value, key: &str, default: i32, min: i32, max: i32) -> i32 {
    cfg.get(key).and_then(Value::as_i64).map(|v| v.clamp(i64::from(min), i64::from(max)) as i32).unwrap_or(default).clamp(min, max)
}

/// A paused account (a report is being checked) can't reach anyone new or old.
fn not_paused(u: &UserRow) -> AppResult<()> {
    if u.status == "paused" {
        return Err(AppError::forbidden("paused", "Your account is paused while our safety team checks a report."));
    }
    Ok(())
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

/// The app calls this after AdMob reports the rewarded ad was watched. The app
/// can lie, so it's slowed to one claim per ad's length and capped per day; with
/// `REWARDED_SSV_REQUIRED=true` only Google's signed callback grants skips.
pub async fn claim_rewarded_skips(State(state): State<AppState>, ActiveUser(u): ActiveUser) -> AppResult<Json<Value>> {
    let cfg = require(&state, &u, "rewarded_ads").await?;
    if state.cfg.rewarded_ssv_required {
        // Skips arrive through the SSV callback; just report the balance.
        return Ok(Json(json!({ "added": 0, "skips_left": skips_left(&state, &u).await?, "verified_by": "admob" })));
    }
    if !state.limiter.check(&format!("rewarded:{}", u.id), 1, std::time::Duration::from_secs(20)) {
        return Err(AppError::too_many("slow_down", "Watch the whole ad first.", Some(20)));
    }
    let added = grant_rewarded(&state, u.id, &cfg).await?;
    Ok(Json(json!({ "added": added, "skips_left": skips_left(&state, &u).await? })))
}

/// Add one ad's worth of skips, within the day's cap, in one statement.
async fn grant_rewarded(state: &AppState, user: Uuid, cfg: &Value) -> AppResult<i32> {
    let per_ad = cfg_int(cfg, "skips_per_ad", 5, 1, 50);
    let max = cfg_int(cfg, "max_per_day", 4, 0, 50);
    let today = (Utc::now() + Duration::minutes(330)).date_naive();
    let row: Option<(i32,)> = sqlx::query_as(
        "INSERT INTO daily_usage (user_id, day, skips, rewarded_skips) VALUES ($1, $2, 0, $3)
         ON CONFLICT (user_id, day) DO UPDATE SET rewarded_skips = daily_usage.rewarded_skips + $3
         WHERE daily_usage.rewarded_skips + $3 <= $4
         RETURNING rewarded_skips",
    )
    .bind(user)
    .bind(today)
    .bind(per_ad)
    .bind(per_ad * max)
    .fetch_optional(&state.db)
    .await?;
    match row {
        Some(_) => Ok(per_ad),
        None => Err(AppError::too_many("ad_limit", "That's all the free skips from ads for today.", None)),
    }
}

/// AdMob's server-side verification callback. Google calls it after a rewarded
/// ad finishes; the app sets the account tag as the SSV user id.
pub async fn admob_ssv(State(state): State<AppState>, uri: axum::http::Uri) -> AppResult<Json<Value>> {
    let raw = uri.query().unwrap_or("");
    let reward = crate::ssv::verify(state.ssv.as_ref(), raw).await.map_err(|e| {
        tracing::warn!(error = %e, "bad SSV callback");
        AppError::forbidden("bad_signature", "Not a valid AdMob callback.")
    })?;
    // Google signs callbacks for every app on AdMob. Someone could point their
    // own app's rewarded ad at this address with a Tapri account as the user.
    if !crate::ssv::ad_unit_matches(&state.cfg.admob_ssv_ad_unit, &reward.ad_unit) {
        tracing::warn!(ad_unit = %reward.ad_unit, "SSV callback for another ad unit");
        return Err(AppError::forbidden("wrong_ad_unit", "Not a callback for Tapri's ad."));
    }
    let user = Uuid::parse_str(&reward.user_id).map_err(|_| AppError::bad_request("bad_user", "Unknown user."))?;
    let u = load_user(&state, user).await.map_err(|_| AppError::bad_request("bad_user", "Unknown user."))?;
    // One grant per ad view, even if Google (or anyone) replays the callback.
    let fresh = sqlx::query("INSERT INTO rewarded_ssv (transaction_id, user_id) VALUES ($1, $2) ON CONFLICT DO NOTHING")
        .bind(&reward.transaction_id)
        .bind(u.id)
        .execute(&state.db)
        .await?;
    if fresh.rows_affected() == 0 {
        return Ok(Json(json!({ "ok": true, "duplicate": true })));
    }
    // While the app's own claim still grants skips, a callback must not grant
    // them a second time.
    if !state.cfg.rewarded_ssv_required {
        return Ok(Json(json!({ "ok": true, "added": 0 })));
    }
    let cfg = require(&state, &u, "rewarded_ads").await?;
    let added = grant_rewarded(&state, u.id, &cfg).await.unwrap_or(0);
    Ok(Json(json!({ "ok": true, "added": added })))
}

pub async fn claim_streak(State(state): State<AppState>, ActiveUser(u): ActiveUser) -> AppResult<Json<Value>> {
    let cfg = require(&state, &u, "daily_streaks").await?;
    let per_day = cfg_int(&cfg, "coins_per_day", 10, 0, 1000);
    let today = (Utc::now() + Duration::minutes(330)).date_naive();
    // Claim the day and add the coins together; a second claim in parallel
    // finds the day already taken and adds nothing.
    let mut tx = state.db.begin().await?;
    let row: Option<(i32,)> = sqlx::query_as(
        "UPDATE users SET
             streak_days = CASE WHEN streak_last = $2::date - 1 THEN streak_days + 1 ELSE 1 END,
             streak_last = $2
         WHERE id = $1 AND (streak_last IS NULL OR streak_last <> $2)
         RETURNING streak_days",
    )
    .bind(u.id)
    .bind(today)
    .fetch_optional(&mut *tx)
    .await?;
    let Some((days,)) = row else {
        return Err(AppError::bad_request("already_claimed", "Come back tomorrow for your next reward."));
    };
    let (coins,): (i32,) = sqlx::query_as("UPDATE users SET coins = coins + $2 WHERE id = $1 RETURNING coins")
        .bind(u.id)
        .bind(per_day)
        .fetch_one(&mut *tx)
        .await?;
    sqlx::query("INSERT INTO coin_ledger (id, user_id, delta, reason, ref) VALUES ($1, $2, $3, 'streak', NULL)")
        .bind(Uuid::new_v4())
        .bind(u.id)
        .bind(per_day)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(Json(json!({ "streak_days": days, "coins_added": per_day, "coins": coins })))
}

#[derive(Deserialize)]
pub struct BuddyRequest {
    pub history: Vec<BuddyTurn>,
}

pub async fn buddy_reply(
    State(state): State<AppState>,
    ActiveUser(u): ActiveUser,
    AppJson(req): AppJson<BuddyRequest>,
) -> AppResult<Json<Value>> {
    require(&state, &u, "ai_buddy").await?;
    if !state.limiter.check(&format!("buddy:{}", u.id), 30, std::time::Duration::from_secs(60)) {
        return Err(AppError::too_many("slow_down", "Slow down a little.", Some(30)));
    }
    let history: Vec<BuddyTurn> = req
        .history
        .into_iter()
        .rev()
        .take(20)
        .rev()
        .map(|t| BuddyTurn { from: t.from.chars().take(8).collect(), text: t.text.chars().take(1000).collect() })
        .collect();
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
    AppJson(req): AppJson<PurchaseRequest>,
) -> AppResult<Json<Value>> {
    if req.purchase_token.is_empty() || req.purchase_token.len() > 512 || req.product_id.len() > 64 {
        return Err(AppError::bad_request("purchase_invalid", "Unknown purchase"));
    }
    // Claim the token first, inside the transaction: a second request with the
    // same token waits on the unique index, then finds it taken.
    let mut tx = state.db.begin().await?;
    let claimed = sqlx::query(
        "INSERT INTO purchases (id, user_id, product_id, purchase_token) VALUES ($1, $2, $3, $4) ON CONFLICT (purchase_token) DO NOTHING",
    )
    .bind(Uuid::new_v4())
    .bind(u.id)
    .bind(&req.product_id)
    .bind(&req.purchase_token)
    .execute(&mut *tx)
    .await?;
    if claimed.rows_affected() == 0 {
        // A subscription keeps its token when it renews, so the account that
        // bought it may check it again to extend Plus. Anyone else, or a coin
        // pack, gets "already used".
        let owner: Option<(Uuid, String, Option<chrono::DateTime<Utc>>)> =
            sqlx::query_as("SELECT user_id, product_id, voided_at FROM purchases WHERE purchase_token = $1 FOR UPDATE")
                .bind(&req.purchase_token)
                .fetch_optional(&mut *tx)
                .await?;
        let renewal = matches!(&owner, Some((who, product, None)) if *who == u.id && *product == req.product_id
            && matches!(crate::billing::product_kind(product), Some(Verified::Subscription { .. })));
        if !renewal {
            return Err(AppError::bad_request("already_used", "This purchase was already added."));
        }
    }
    let verified = state
        .billing
        .verify(u.id, &req.product_id, &req.purchase_token)
        .await
        .map_err(|e| AppError::bad_request("purchase_invalid", e))?;
    match verified {
        Verified::Subscription { expires_at } => {
            sqlx::query("UPDATE users SET tier = 'plus', plus_until = GREATEST(COALESCE(plus_until, now()), $2) WHERE id = $1")
                .bind(u.id)
                .bind(expires_at)
                .execute(&mut *tx)
                .await?;
            sqlx::query("UPDATE purchases SET checked_at = now() WHERE purchase_token = $1").bind(&req.purchase_token).execute(&mut *tx).await?;
        }
        Verified::Coins { amount } => {
            // Bought coins can be tipped; free ones can't (see migration 0007).
            sqlx::query("UPDATE users SET coins = coins + $2, tippable_coins = tippable_coins + $2 WHERE id = $1").bind(u.id).bind(amount).execute(&mut *tx).await?;
            sqlx::query("UPDATE purchases SET granted_coins = $2 WHERE purchase_token = $1")
                .bind(&req.purchase_token)
                .bind(amount)
                .execute(&mut *tx)
                .await?;
            sqlx::query("INSERT INTO coin_ledger (id, user_id, delta, reason, ref) VALUES ($1, $2, $3, 'purchase', $4)")
                .bind(Uuid::new_v4())
                .bind(u.id)
                .bind(amount)
                .bind(&req.product_id)
                .execute(&mut *tx)
                .await?;
        }
    }
    tx.commit().await?;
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
    AppJson(req): AppJson<GiftRequest>,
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
    let cost = cfg_int(&cfg, "cost_coins", 50, 1, 100_000);
    let minutes = i64::from(cfg_int(&cfg, "minutes", 30, 1, 24 * 60));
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
    AppJson(req): AppJson<FriendRequest>,
) -> AppResult<Json<Value>> {
    not_paused(&u)?;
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
    let online = |id: &Uuid| state.matcher.is_waiting(*id);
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
    crate::routes::safety::close_friend_room(&state, x, y);
    Ok(Json(json!({ "removed": true })))
}

/// Open a private room with a friend (both must be friends). Text only.
pub async fn chat_with_friend(
    State(state): State<AppState>,
    ActiveUser(u): ActiveUser,
    Path(other): Path<Uuid>,
) -> AppResult<Json<Value>> {
    not_paused(&u)?;
    require(&state, &u, "add_friend").await?;
    let (x, y) = if u.id < other { (u.id, other) } else { (other, u.id) };
    let ok: (i64,) = sqlx::query_as("SELECT count(*) FROM friends WHERE user_a = $1 AND user_b = $2").bind(x).bind(y).fetch_one(&state.db).await?;
    if ok.0 == 0 {
        return Err(AppError::not_found("Not friends."));
    }
    // Stable room per pair so both phones meet in the same room.
    let room = crate::routes::safety::friend_room(x, y);
    let _ = state.rooms.create_room(&room, 2).await;
    let token = state.minter.join_token(&room, &u.id.to_string(), u.nickname.as_deref().unwrap_or("Someone"), "text");
    Ok(Json(json!({ "room_id": room, "livekit_url": state.cfg.livekit_ws_url, "token": token })))
}
