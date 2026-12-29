//! The signed-in user's own account.

use axum::extract::State;
use axum::Json;
use chrono::{Datelike, NaiveDate, Utc};
use serde::Deserialize;
use serde_json::{json, Value};
use uuid::Uuid;

use crate::auth::{AuthUser, UserRow, USER_COLS};
use crate::error::{AppError, AppJson, AppResult};
use crate::state::AppState;
use crate::validate::{age_on, clean_tags, valid_nickname, valid_region};

pub async fn load_user(state: &AppState, id: Uuid) -> AppResult<UserRow> {
    sqlx::query_as(&format!("SELECT {USER_COLS} FROM users WHERE id = $1"))
        .bind(id)
        .fetch_optional(&state.db)
        .await?
        .ok_or_else(|| AppError::not_found("No such user."))
}

/// What sign-up still needs. The app reads this to pick the next screen.
pub fn missing_parts(state: &AppState, u: &UserRow) -> Vec<&'static str> {
    [
        u.birth_year.is_none().then_some("date_of_birth"),
        u.nickname.is_none().then_some("nickname"),
        (u.interests.len() < 3).then_some("interests"),
        u.languages.is_empty().then_some("languages"),
        (u.rules_version.unwrap_or(0) < state.cfg.rules_version).then_some("rules"),
    ]
    .into_iter()
    .flatten()
    .collect()
}

pub fn me_view(state: &AppState, u: &UserRow) -> Value {
    json!({
        "missing": missing_parts(state, u),
        "id": u.id,
        "nickname": u.nickname,
        "avatar": u.avatar,
        "interests": u.interests,
        "languages": u.languages,
        "region": u.region,
        "status": u.status,
        "profile_complete": u.status != "pending",
        "rules_version_required": state.cfg.rules_version,
        "rules_accepted": u.rules_version.unwrap_or(0) >= state.cfg.rules_version,
        "plus": u.is_plus(),
        "plus_until": u.plus_until,
        "karma": u.karma,
        "coins": u.coins,
        "verified": u.verified,
        "created_at": u.created_at,
        "chat_skin": u.chat_skin,
        "profile_theme": u.profile_theme,
        "creator_earnings": u.creator_earnings,
    })
}

pub async fn me_json(state: &AppState, id: Uuid) -> AppResult<Value> {
    let u = load_user(state, id).await?;
    Ok(me_view(state, &u))
}

pub async fn get_me(State(state): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<Value>> {
    Ok(Json(me_view(&state, &u)))
}

#[derive(Deserialize)]
pub struct ProfileUpdate {
    pub nickname: Option<String>,
    pub avatar: Option<String>,
    /// YYYY-MM-DD. Can be set once; it can't be changed afterwards.
    pub date_of_birth: Option<String>,
    /// The rules version the user just accepted.
    pub accept_rules_version: Option<i32>,
    pub interests: Option<Vec<String>>,
    pub languages: Option<Vec<String>>,
    pub region: Option<String>,
}

const AVATARS: &[&str] = &["chai", "kite", "lotus", "tiger", "peacock", "mango", "rocket", "guitar", "cricket", "moon", "star", "book"];

pub async fn put_profile(
    State(state): State<AppState>,
    AuthUser(u): AuthUser,
    AppJson(p): AppJson<ProfileUpdate>,
) -> AppResult<Json<Value>> {
    let mut tx = state.db.begin().await?;

    if let Some(dob) = &p.date_of_birth {
        // Locked for the rest of the transaction, so two requests at once can't
        // both see "not set yet" and both write a date.
        let has_dob: (bool,) = sqlx::query_as("SELECT dob_enc IS NOT NULL FROM users WHERE id = $1 FOR UPDATE")
            .bind(u.id)
            .fetch_one(&mut *tx)
            .await?;
        if has_dob.0 {
            return Err(AppError::bad_request("dob_locked", "Date of birth can't be changed. Contact support if it's wrong."));
        }
        let d = NaiveDate::parse_from_str(dob, "%Y-%m-%d")
            .map_err(|_| AppError::bad_request("bad_dob", "Enter your date of birth."))?;
        let today = Utc::now().date_naive();
        let age = age_on(d, today);
        if !(0..=120).contains(&age) {
            return Err(AppError::bad_request("bad_dob", "Enter your real date of birth."));
        }
        if age < 18 {
            // Under 18s can't use the app. Ban the number (no date of birth is kept)
            // so the check can't be retried with another date.
            let ph: (Option<Vec<u8>>,) = sqlx::query_as("SELECT phone_hash FROM users WHERE id = $1")
                .bind(u.id)
                .fetch_one(&mut *tx)
                .await?;
            sqlx::query("INSERT INTO bans (id, phone_hash, user_id, reason) VALUES ($1, $2, $3, 'under_18')")
                .bind(Uuid::new_v4())
                .bind(ph.0)
                .bind(u.id)
                .execute(&mut *tx)
                .await?;
            // Ban the phones this account signed in on too, so a second number on
            // the same phone doesn't get another try.
            sqlx::query(
                "INSERT INTO bans (id, device_id, user_id, reason)
                 SELECT gen_random_uuid(), device_id, $1, 'under_18' FROM devices WHERE user_id = $1",
            )
            .bind(u.id)
            .execute(&mut *tx)
            .await?;
            sqlx::query("UPDATE users SET status = 'banned', token_version = token_version + 1 WHERE id = $1")
                .bind(u.id)
                .execute(&mut *tx)
                .await?;
            tx.commit().await?;
            return Err(AppError::forbidden("under_18", "Tapri is only for people 18 and over."));
        }
        sqlx::query("UPDATE users SET dob_enc = $2, birth_year = $3 WHERE id = $1")
            .bind(u.id)
            .bind(state.crypto.encrypt(dob))
            .bind(d.year())
            .execute(&mut *tx)
            .await?;
    }

    if let Some(n) = &p.nickname {
        let n = valid_nickname(n).map_err(|m| AppError::bad_request("bad_nickname", m))?;
        sqlx::query("UPDATE users SET nickname = $2 WHERE id = $1").bind(u.id).bind(n).execute(&mut *tx).await?;
    }
    if let Some(a) = &p.avatar {
        if !AVATARS.contains(&a.as_str()) {
            return Err(AppError::bad_request("bad_avatar", "Pick one of the avatars."));
        }
        sqlx::query("UPDATE users SET avatar = $2 WHERE id = $1").bind(u.id).bind(a).execute(&mut *tx).await?;
    }
    if let Some(list) = &p.interests {
        let clean = clean_tags(list, 10, 24);
        sqlx::query("UPDATE users SET interests = $2 WHERE id = $1").bind(u.id).bind(&clean).execute(&mut *tx).await?;
    }
    if let Some(list) = &p.languages {
        let clean = clean_tags(list, 6, 20);
        sqlx::query("UPDATE users SET languages = $2 WHERE id = $1").bind(u.id).bind(&clean).execute(&mut *tx).await?;
    }
    if let Some(r) = &p.region {
        let r = valid_region(r).map_err(|m| AppError::bad_request("bad_region", m))?;
        sqlx::query("UPDATE users SET region = $2 WHERE id = $1").bind(u.id).bind(r).execute(&mut *tx).await?;
    }
    if let Some(v) = p.accept_rules_version {
        if v != state.cfg.rules_version {
            return Err(AppError::bad_request("old_rules", "Accept the current community rules."));
        }
        sqlx::query("UPDATE users SET rules_version = $2 WHERE id = $1").bind(u.id).bind(v).execute(&mut *tx).await?;
    }

    // A pending account becomes active once every required part is in place.
    let row: (String, bool, Option<String>, Vec<String>, Vec<String>, Option<i32>) = sqlx::query_as(
        "SELECT status, dob_enc IS NOT NULL, nickname, interests, languages, rules_version FROM users WHERE id = $1",
    )
    .bind(u.id)
    .fetch_one(&mut *tx)
    .await?;
    let (status, has_dob, nick, interests, languages, rules) = row;
    if status == "pending" {
        let missing: Vec<&str> = [
            (!has_dob).then_some("date_of_birth"),
            nick.is_none().then_some("nickname"),
            (interests.len() < 3).then_some("interests"),
            languages.is_empty().then_some("languages"),
            (rules.unwrap_or(0) < state.cfg.rules_version).then_some("rules"),
        ]
        .into_iter()
        .flatten()
        .collect();
        if missing.is_empty() {
            sqlx::query("UPDATE users SET status = 'active' WHERE id = $1").bind(u.id).execute(&mut *tx).await?;
        }
        tx.commit().await?;
        return Ok(Json(me_json(&state, u.id).await?));
    }
    tx.commit().await?;
    Ok(Json(me_json(&state, u.id).await?))
}

/// Sign out on every phone.
pub async fn logout(State(state): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<Value>> {
    sqlx::query("UPDATE users SET token_version = token_version + 1 WHERE id = $1").bind(u.id).execute(&state.db).await?;
    state.matcher.cancel(u.id);
    state.presence.remove(u.id);
    Ok(Json(json!({ "ok": true })))
}

/// Delete the account and its personal data. Bans stay (tied to the number's
/// hash) and the 90-day match log stays, as the plan and the IT Rules require.
/// The number's keyed hash is kept for 24 hours (30 days under review) so a
/// deletion can't reset limits or escape a safety review.
pub async fn delete_account(state: &AppState, id: Uuid) -> AppResult<()> {
    state.matcher.cancel(id);
    state.presence.remove(id);
    crate::routes::matching::end_open_chats(state, id, "account_deleted").await?;
    crate::routes::safety::leave_all_rooms(state, id).await;
    let mut tx = state.db.begin().await?;
    // Deleting must not be a way out of a safety review or today's limits:
    // remember the number's hash for a day, and if a report is open or the
    // account is paused, keep the number and its phones out for 30 days.
    let row: Option<(Option<Vec<u8>>, String)> = sqlx::query_as("SELECT phone_hash, status FROM users WHERE id = $1 FOR UPDATE")
        .bind(id)
        .fetch_optional(&mut *tx)
        .await?;
    let Some((phone_hash, status)) = row else { return Ok(()) };
    let open: (i64,) = sqlx::query_as("SELECT count(*) FROM reports WHERE reported = $1 AND status = 'open'")
        .bind(id)
        .fetch_one(&mut *tx)
        .await?;
    if let Some(ph) = &phone_hash {
        sqlx::query("INSERT INTO account_deletions (phone_hash) VALUES ($1)").bind(ph).execute(&mut *tx).await?;
    }
    if status == "paused" || open.0 > 0 {
        let until = chrono::Utc::now() + chrono::Duration::days(30);
        sqlx::query("INSERT INTO bans (id, phone_hash, user_id, reason, expires_at) VALUES ($1, $2, $3, 'deleted_under_review', $4)")
            .bind(Uuid::new_v4())
            .bind(&phone_hash)
            .bind(id)
            .bind(until)
            .execute(&mut *tx)
            .await?;
        sqlx::query(
            "INSERT INTO bans (id, device_id, user_id, reason, expires_at)
             SELECT gen_random_uuid(), device_id, $1, 'deleted_under_review', $2 FROM devices WHERE user_id = $1",
        )
        .bind(id)
        .bind(until)
        .execute(&mut *tx)
        .await?;
    }
    sqlx::query(
        "UPDATE users SET status = 'deleted', phone_hash = NULL, phone_enc = NULL, dob_enc = NULL, nickname = NULL,
           avatar = NULL, interests = '{}', languages = '{}', region = NULL, birth_year = NULL, coins = 0,
           token_version = token_version + 1
         WHERE id = $1",
    )
    .bind(id)
    .execute(&mut *tx)
    .await?;
    sqlx::query("DELETE FROM blocks WHERE blocker = $1 OR blocked = $1").bind(id).execute(&mut *tx).await?;
    sqlx::query("DELETE FROM daily_usage WHERE user_id = $1").bind(id).execute(&mut *tx).await?;
    // The phone ids stay (they hold no personal details), so deleting and
    // re-registering doesn't reset the accounts-per-phone limit.
    sqlx::query("DELETE FROM friends WHERE user_a = $1 OR user_b = $1").bind(id).execute(&mut *tx).await?;
    sqlx::query("DELETE FROM friend_requests WHERE from_user = $1 OR to_user = $1").bind(id).execute(&mut *tx).await?;
    tx.commit().await?;
    Ok(())
}

pub async fn delete_me(State(state): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<Value>> {
    delete_account(&state, u.id).await?;
    Ok(Json(json!({ "deleted": true })))
}
