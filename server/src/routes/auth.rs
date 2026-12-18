//! Phone sign-in with one-time codes.

use std::time::Duration;

use axum::extract::State;
use axum::Json;
use chrono::Utc;
use serde::Deserialize;
use serde_json::{json, Value};
use uuid::Uuid;

use crate::auth::issue_session;
use crate::crypto::ct_eq;
use crate::error::{AppError, AppResult};
use crate::routes::me::me_json;
use crate::state::AppState;
use crate::validate::normalize_phone;

const CODE_TTL_MINUTES: i64 = 5;
const MAX_SENDS_PER_WINDOW: i32 = 3;
const SEND_WINDOW_MINUTES: i64 = 15;
const MAX_ATTEMPTS: i32 = 5;

#[derive(Deserialize)]
pub struct OtpRequest {
    pub phone: String,
}

pub async fn is_banned(state: &AppState, phone_hash: Option<&[u8]>, device_id: Option<&str>) -> AppResult<bool> {
    let row: (i64,) = sqlx::query_as(
        "SELECT count(*) FROM bans WHERE (expires_at IS NULL OR expires_at > now())
           AND ((phone_hash IS NOT NULL AND phone_hash = $1) OR (device_id IS NOT NULL AND device_id = $2))",
    )
    .bind(phone_hash)
    .bind(device_id)
    .fetch_one(&state.db)
    .await?;
    Ok(row.0 > 0)
}

/// Issue a code. Shared by app sign-in and the web account-deletion page.
pub async fn send_code(state: &AppState, phone_raw: &str) -> AppResult<String> {
    let phone = normalize_phone(phone_raw)
        .ok_or_else(|| AppError::bad_request("bad_phone", "Enter a 10-digit Indian mobile number."))?;
    if !state.limiter.check("otp-global", 2000, Duration::from_secs(60)) {
        return Err(AppError::too_many("busy", "Too many requests. Try again in a minute.", Some(60)));
    }
    let ph = state.crypto.hash(&phone);
    let existing: Option<(i32, chrono::DateTime<Utc>)> =
        sqlx::query_as("SELECT sent_count, window_start FROM otp_codes WHERE phone_hash = $1")
            .bind(&ph)
            .fetch_optional(&state.db)
            .await?;
    let now = Utc::now();
    let (count, window_start) = match existing {
        Some((c, w)) if now - w < chrono::Duration::minutes(SEND_WINDOW_MINUTES) => (c + 1, w),
        _ => (1, now),
    };
    if count > MAX_SENDS_PER_WINDOW {
        let wait = (window_start + chrono::Duration::minutes(SEND_WINDOW_MINUTES) - now).num_seconds().max(1) as u64;
        return Err(AppError::too_many("otp_limit", "Too many codes sent. Wait a few minutes and try again.", Some(wait)));
    }
    let code = state.otp.make_code();
    let code_hash = state.crypto.hash_code(&ph, &code);
    sqlx::query(
        "INSERT INTO otp_codes (phone_hash, code_hash, expires_at, attempts, sent_count, window_start)
         VALUES ($1, $2, $3, 0, $4, $5)
         ON CONFLICT (phone_hash) DO UPDATE SET code_hash = $2, expires_at = $3, attempts = 0, sent_count = $4, window_start = $5",
    )
    .bind(&ph)
    .bind(&code_hash)
    .bind(now + chrono::Duration::minutes(CODE_TTL_MINUTES))
    .bind(count)
    .bind(window_start)
    .execute(&state.db)
    .await?;
    state.otp.send(&phone, &code).await.map_err(|e| {
        tracing::error!(error = %e, "OTP send failed");
        AppError::internal("We couldn't send the code. Try again.")
    })?;
    Ok(phone)
}

/// Check a code and use it up. Returns the normalised phone and its hash.
pub async fn check_code(state: &AppState, phone_raw: &str, code: &str) -> AppResult<(String, Vec<u8>)> {
    let phone = normalize_phone(phone_raw)
        .ok_or_else(|| AppError::bad_request("bad_phone", "Enter a 10-digit Indian mobile number."))?;
    let ph = state.crypto.hash(&phone);
    let row: Option<(Vec<u8>, chrono::DateTime<Utc>, i32)> =
        sqlx::query_as("SELECT code_hash, expires_at, attempts FROM otp_codes WHERE phone_hash = $1")
            .bind(&ph)
            .fetch_optional(&state.db)
            .await?;
    let bad = || AppError::bad_request("bad_code", "That code isn't right. Check the SMS and try again.");
    let Some((stored, expires, attempts)) = row else { return Err(bad()) };
    if attempts >= MAX_ATTEMPTS {
        return Err(AppError::too_many("otp_attempts", "Too many wrong codes. Ask for a new one.", None));
    }
    if expires < Utc::now() {
        return Err(AppError::bad_request("code_expired", "That code has expired. Ask for a new one."));
    }
    let given = state.crypto.hash_code(&ph, code.trim());
    if !ct_eq(&hex::encode(&given), &hex::encode(&stored)) {
        sqlx::query("UPDATE otp_codes SET attempts = attempts + 1 WHERE phone_hash = $1")
            .bind(&ph)
            .execute(&state.db)
            .await?;
        return Err(bad());
    }
    // Used once: expire it but keep the send-rate window.
    sqlx::query("UPDATE otp_codes SET expires_at = now() - interval '1 second' WHERE phone_hash = $1")
        .bind(&ph)
        .execute(&state.db)
        .await?;
    Ok((phone, ph))
}

pub async fn request_otp(State(state): State<AppState>, Json(req): Json<OtpRequest>) -> AppResult<Json<Value>> {
    let phone = normalize_phone(&req.phone)
        .ok_or_else(|| AppError::bad_request("bad_phone", "Enter a 10-digit Indian mobile number."))?;
    if is_banned(&state, Some(&state.crypto.hash(&phone)), None).await? {
        return Err(AppError::forbidden("banned", "This number can't be used on Tapri."));
    }
    send_code(&state, &req.phone).await?;
    Ok(Json(json!({ "sent": true, "expires_in_secs": CODE_TTL_MINUTES * 60, "resend_after_secs": 30 })))
}

#[derive(Deserialize)]
pub struct VerifyRequest {
    pub phone: String,
    pub code: String,
    pub device_id: String,
}

pub async fn verify_otp(State(state): State<AppState>, Json(req): Json<VerifyRequest>) -> AppResult<Json<Value>> {
    let device = req.device_id.trim();
    if device.is_empty() || device.len() > 128 {
        return Err(AppError::bad_request("bad_device", "Missing device id."));
    }
    let (phone, ph) = check_code(&state, &req.phone, &req.code).await?;
    if is_banned(&state, Some(&ph), Some(device)).await? {
        return Err(AppError::forbidden("banned", "This number or phone can't be used on Tapri."));
    }

    let existing: Option<(Uuid, String, i32)> =
        sqlx::query_as("SELECT id, status, token_version FROM users WHERE phone_hash = $1")
            .bind(&ph)
            .fetch_optional(&state.db)
            .await?;
    let (user_id, token_version, is_new) = match existing {
        Some((_, status, _)) if status == "banned" => {
            return Err(AppError::forbidden("banned", "This account is banned for breaking the community rules."));
        }
        Some((id, _, ver)) => (id, ver, false),
        None => {
            let known: (i64,) = sqlx::query_as("SELECT count(DISTINCT user_id) FROM devices WHERE device_id = $1")
                .bind(device)
                .fetch_one(&state.db)
                .await?;
            if known.0 >= state.cfg.max_accounts_per_device {
                return Err(AppError::too_many(
                    "device_limit",
                    "Too many accounts on this phone. Sign in with a number you used before.",
                    None,
                ));
            }
            let id = Uuid::new_v4();
            sqlx::query("INSERT INTO users (id, phone_hash, phone_enc) VALUES ($1, $2, $3)")
                .bind(id)
                .bind(&ph)
                .bind(state.crypto.encrypt(&phone))
                .execute(&state.db)
                .await?;
            (id, 0, true)
        }
    };
    sqlx::query("INSERT INTO devices (device_id, user_id) VALUES ($1, $2) ON CONFLICT DO NOTHING")
        .bind(device)
        .bind(user_id)
        .execute(&state.db)
        .await?;
    sqlx::query("UPDATE users SET last_active_at = now() WHERE id = $1").bind(user_id).execute(&state.db).await?;

    let token = issue_session(&state.cfg.jwt_secret, user_id, token_version);
    let me = me_json(&state, user_id).await?;
    Ok(Json(json!({ "token": token, "new_user": is_new, "me": me })))
}
