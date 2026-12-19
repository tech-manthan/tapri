//! Phone sign-in with one-time codes.

use std::time::Duration;

use axum::extract::State;
use axum::Json;
use chrono::Utc;
use serde::Deserialize;
use serde_json::{json, Value};
use uuid::Uuid;

use crate::auth::issue_session;
use crate::client_ip::ClientIp;
use crate::crypto::ct_eq;
use crate::error::{AppError, AppJson, AppResult};
use crate::routes::me::me_json;
use crate::state::AppState;
use crate::validate::normalize_phone;

const CODE_TTL_MINUTES: i64 = 5;
const MAX_SENDS_PER_WINDOW: i32 = 3;
const SEND_WINDOW_MINUTES: i64 = 15;
/// Wrong tries per code. Kept low because an attacker can spread guesses over
/// many numbers; see docs/security/report.md (round 2).
const MAX_ATTEMPTS: i32 = 3;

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

/// Most codes one number can be sent in a day, and most code tries in a day.
const MAX_SENDS_PER_DAY: i32 = 10;
const MAX_TRIES_PER_DAY: i32 = 10;

fn otp_limit_error(wait: u64) -> AppError {
    AppError::too_many("otp_limit", "Too many codes sent. Wait a few minutes and try again.", Some(wait))
}

/// Issue a code. Shared by app sign-in and the web account-deletion page.
///
/// The rate checks and the write are one statement, so parallel requests can't
/// slip past the limits. A new code inside the same 15-minute window keeps the
/// wrong-try count, so asking for a fresh code doesn't buy fresh guesses.
pub async fn send_code(state: &AppState, phone_raw: &str) -> AppResult<String> {
    let phone = normalize_phone(phone_raw)
        .ok_or_else(|| AppError::bad_request("bad_phone", "Enter a 10-digit Indian mobile number."))?;
    if state.limiter.count("otp-global-day", Duration::from_secs(86_400)) >= state.cfg.otp_global_per_day
        || !state.limiter.check("otp-global", state.cfg.otp_global_per_min, Duration::from_secs(60))
    {
        return Err(AppError::too_many("busy", "Too many requests. Try again in a minute.", Some(60)));
    }
    state.limiter.check("otp-global-day", usize::MAX, Duration::from_secs(86_400));
    let ph = state.crypto.hash(&phone);
    let code = state.otp.make_code();
    let code_hash = state.crypto.hash_code(&ph, &code);
    let expires = Utc::now() + chrono::Duration::minutes(CODE_TTL_MINUTES);
    let in_window = format!("otp_codes.window_start > now() - interval '{SEND_WINDOW_MINUTES} minutes'");
    let sql = format!(
        "INSERT INTO otp_codes (phone_hash, code_hash, expires_at, attempts, sent_count, window_start, sends_today, sends_day)
         VALUES ($1, $2, $3, 0, 1, now(), 1, CURRENT_DATE)
         ON CONFLICT (phone_hash) DO UPDATE SET
             code_hash = $2,
             expires_at = $3,
             attempts = CASE WHEN {in_window} THEN otp_codes.attempts ELSE 0 END,
             sent_count = CASE WHEN {in_window} THEN otp_codes.sent_count + 1 ELSE 1 END,
             window_start = CASE WHEN {in_window} THEN otp_codes.window_start ELSE now() END,
             sends_today = CASE WHEN otp_codes.sends_day = CURRENT_DATE THEN otp_codes.sends_today + 1 ELSE 1 END,
             sends_day = CURRENT_DATE
         WHERE (NOT ({in_window}) OR otp_codes.sent_count < $4)
           AND (otp_codes.sends_day <> CURRENT_DATE OR otp_codes.sends_today < $5)
         RETURNING sent_count"
    );
    let sent: Option<(i32,)> = sqlx::query_as(&sql)
        .bind(&ph)
        .bind(&code_hash)
        .bind(expires)
        .bind(MAX_SENDS_PER_WINDOW)
        .bind(MAX_SENDS_PER_DAY)
        .fetch_optional(&state.db)
        .await?;
    if sent.is_none() {
        let row: Option<(chrono::DateTime<Utc>, i32)> =
            sqlx::query_as("SELECT window_start, sends_today FROM otp_codes WHERE phone_hash = $1")
                .bind(&ph)
                .fetch_optional(&state.db)
                .await?;
        let wait = match row {
            Some((_, today)) if today >= MAX_SENDS_PER_DAY => 6 * 3600,
            Some((w, _)) => (w + chrono::Duration::minutes(SEND_WINDOW_MINUTES) - Utc::now()).num_seconds().max(1) as u64,
            None => 60,
        };
        return Err(otp_limit_error(wait));
    }
    state.otp.send(&phone, &code).await.map_err(|e| {
        tracing::error!(error = %e, "OTP send failed");
        AppError::internal("We couldn't send the code. Try again.")
    })?;
    Ok(phone)
}

/// Check a code and use it up. Returns the normalised phone and its hash.
///
/// Every try is counted before the code is compared, in one statement, so a
/// burst of parallel guesses gets no more than `MAX_ATTEMPTS` tries in all.
pub async fn check_code(state: &AppState, phone_raw: &str, code: &str) -> AppResult<(String, Vec<u8>)> {
    let phone = normalize_phone(phone_raw)
        .ok_or_else(|| AppError::bad_request("bad_phone", "Enter a 10-digit Indian mobile number."))?;
    let ph = state.crypto.hash(&phone);
    let bad = || AppError::bad_request("bad_code", "That code isn't right. Check the SMS and try again.");
    let counted: Option<(Vec<u8>, chrono::DateTime<Utc>)> = sqlx::query_as(
        "UPDATE otp_codes SET
             attempts = attempts + 1,
             tries_today = CASE WHEN tries_day = CURRENT_DATE THEN tries_today + 1 ELSE 1 END,
             tries_day = CURRENT_DATE
         WHERE phone_hash = $1 AND attempts < $2 AND (tries_day <> CURRENT_DATE OR tries_today < $3)
         RETURNING code_hash, expires_at",
    )
    .bind(&ph)
    .bind(MAX_ATTEMPTS)
    .bind(MAX_TRIES_PER_DAY)
    .fetch_optional(&state.db)
    .await?;
    let Some((stored, expires)) = counted else {
        let exists: Option<(i32,)> = sqlx::query_as("SELECT attempts FROM otp_codes WHERE phone_hash = $1")
            .bind(&ph)
            .fetch_optional(&state.db)
            .await?;
        return match exists {
            None => Err(bad()),
            Some(_) => Err(AppError::too_many(
                "otp_attempts",
                "Too many wrong codes. Wait a while, then ask for a new one.",
                Some((SEND_WINDOW_MINUTES * 60) as u64),
            )),
        };
    };
    if expires < Utc::now() {
        return Err(AppError::bad_request("code_expired", "That code has expired. Ask for a new one."));
    }
    let given = state.crypto.hash_code(&ph, code.trim());
    if !ct_eq(&hex::encode(&given), &hex::encode(&stored)) {
        return Err(bad());
    }
    // Used once: expire it but keep the send-rate window. Only one of several
    // parallel requests with the right code can win this.
    let used = sqlx::query(
        "UPDATE otp_codes SET expires_at = now() - interval '1 second'
         WHERE phone_hash = $1 AND code_hash = $2 AND expires_at > now()",
    )
    .bind(&ph)
    .bind(&stored)
    .execute(&state.db)
    .await?;
    if used.rows_affected() != 1 {
        return Err(AppError::bad_request("code_expired", "That code was already used. Ask for a new one."));
    }
    // A right code clears the wrong tries for the rest of the window.
    sqlx::query("UPDATE otp_codes SET attempts = 0 WHERE phone_hash = $1").bind(&ph).execute(&state.db).await?;
    Ok((phone, ph))
}

/// Per-address limit for sign-in calls, so one machine can't spray many numbers.
pub fn ip_limit(state: &AppState, what: &str, ip: &str, max: usize, window_secs: u64) -> AppResult<()> {
    if state.limiter.check(&format!("{what}:{ip}"), max, Duration::from_secs(window_secs)) {
        Ok(())
    } else {
        Err(AppError::too_many("ip_limit", "Too many tries from this network. Wait a while and try again.", Some(window_secs)))
    }
}

pub async fn request_otp(State(state): State<AppState>, ClientIp(ip): ClientIp, AppJson(req): AppJson<OtpRequest>) -> AppResult<Json<Value>> {
    ip_limit(&state, "otp-ip", &ip, 10, 3600)?;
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

pub async fn verify_otp(State(state): State<AppState>, ClientIp(ip): ClientIp, AppJson(req): AppJson<VerifyRequest>) -> AppResult<Json<Value>> {
    ip_limit(&state, "verify-ip", &ip, 30, 3600)?;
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
            // One sign-up per phone at a time, so parallel sign-ups can't all
            // pass the accounts-per-phone count before any of them is saved.
            let mut tx = state.db.begin().await?;
            sqlx::query("SELECT pg_advisory_xact_lock(hashtext('device:' || $1))").bind(device).execute(&mut *tx).await?;
            let known: (i64,) = sqlx::query_as("SELECT count(DISTINCT user_id) FROM devices WHERE device_id = $1")
                .bind(device)
                .fetch_one(&mut *tx)
                .await?;
            let deleted: (i64,) = sqlx::query_as(
                "SELECT count(*) FROM account_deletions WHERE phone_hash = $1 AND deleted_at > now() - interval '24 hours'",
            )
            .bind(&ph)
            .fetch_one(&mut *tx)
            .await?;
            if deleted.0 > 0 {
                return Err(AppError::too_many(
                    "recently_deleted",
                    "This number deleted a Tapri account in the last 24 hours. You can sign up again tomorrow.",
                    Some(24 * 3600),
                ));
            }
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
                .execute(&mut *tx)
                .await?;
            sqlx::query("INSERT INTO devices (device_id, user_id) VALUES ($1, $2) ON CONFLICT DO NOTHING")
                .bind(device)
                .bind(id)
                .execute(&mut *tx)
                .await?;
            tx.commit().await?;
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
