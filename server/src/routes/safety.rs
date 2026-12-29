//! Report, block and grievance endpoints.

use axum::extract::{Path, State};
use axum::Json;
use chrono::{Duration, Utc};
use serde::Deserialize;
use serde_json::{json, Value};
use uuid::Uuid;

use crate::auth::{ActiveUser, AuthUser};
use crate::error::{AppError, AppJson, AppResult};
use crate::state::AppState;
use crate::validate::check_text;

pub const REPORT_REASONS: &[&str] = &[
    "nudity", "sexual", "harassment", "hate", "under_18", "spam", "scam", "violence", "self_harm", "impersonation", "other",
];

/// IT Rules: nudity, sexual content and impersonation within 24 hours; we use 24h for
/// anything about minors or self-harm too, and 72 hours for the rest.
/// Reasons serious enough that one report pauses the other person at once.
/// For anything else, a pause needs reports from two different people.
pub const PAUSE_NOW_REASONS: &[&str] = &["nudity", "sexual", "under_18"];
/// Most reports one person can file in 24 hours.
pub const MAX_REPORTS_PER_DAY: i64 = 10;
/// How old a reporter's account must be before one severe report pauses someone.
pub const TRUSTED_REPORTER_HOURS: i64 = 24;

pub fn due_hours(reason: &str) -> i64 {
    match reason {
        "nudity" | "sexual" | "impersonation" | "under_18" | "self_harm" | "violence" => 24,
        _ => 72,
    }
}

#[derive(Debug, Deserialize)]
pub struct ReportMessage {
    /// "me" or "them", from the reporter's point of view.
    pub from: String,
    pub text: String,
    /// Unix milliseconds, as seen on the reporter's phone.
    pub at: Option<i64>,
}

#[derive(Debug, Deserialize)]
pub struct ReportRequest {
    pub room_id: Option<String>,
    pub reported_user_id: Uuid,
    pub reason: String,
    pub details: Option<String>,
    #[serde(default)]
    pub messages: Vec<ReportMessage>,
    #[serde(default = "yes")]
    pub also_block: bool,
}

fn yes() -> bool {
    true
}

pub async fn create_report(
    State(state): State<AppState>,
    AuthUser(u): AuthUser,
    AppJson(req): AppJson<ReportRequest>,
) -> AppResult<Json<Value>> {
    if !REPORT_REASONS.contains(&req.reason.as_str()) {
        return Err(AppError::bad_request("bad_reason", "Pick a reason."));
    }
    if req.reported_user_id == u.id {
        return Err(AppError::bad_request("self_report", "You can't report yourself."));
    }
    // You can only report someone you were matched with (or a friend, later).
    let matched: (i64,) = sqlx::query_as(
        "SELECT count(*) FROM match_log WHERE ((user_a = $1 AND user_b = $2) OR (user_a = $2 AND user_b = $1))
           AND ($3::text IS NULL OR room_id = $3) AND started_at > now() - interval '90 days'",
    )
    .bind(u.id)
    .bind(req.reported_user_id)
    .bind(&req.room_id)
    .fetch_one(&state.db)
    .await?;
    let friends: (i64,) = sqlx::query_as("SELECT count(*) FROM friends WHERE (user_a = $1 AND user_b = $2) OR (user_a = $2 AND user_b = $1)")
        .bind(u.id)
        .bind(req.reported_user_id)
        .fetch_one(&state.db)
        .await?;
    let in_room = req.room_id.as_deref().is_some_and(|r| r.starts_with("r_"));
    let roommates = crate::routes::rooms::shared_room(&state, u.id, req.reported_user_id, if in_room { req.room_id.as_deref() } else { None }).await?;
    if matched.0 == 0 && friends.0 == 0 && !roommates {
        return Err(AppError::not_found("We couldn't find that chat."));
    }
    let filed: (i64,) = sqlx::query_as("SELECT count(*) FROM reports WHERE reporter = $1 AND created_at > now() - interval '24 hours'")
        .bind(u.id)
        .fetch_one(&state.db)
        .await?;
    // The count above can't see reports still being written by parallel
    // requests, so the same cap is also kept in memory, where checking and
    // counting is one step.
    if filed.0 >= MAX_REPORTS_PER_DAY
        || !state.limiter.check(&format!("reports:{}", u.id), MAX_REPORTS_PER_DAY as usize, std::time::Duration::from_secs(86_400))
    {
        return Err(AppError::too_many("report_limit", "You've sent a lot of reports today. Our team is looking at them.", None));
    }
    let dup: (i64,) = sqlx::query_as(
        "SELECT count(*) FROM reports WHERE reporter = $1 AND reported = $2 AND created_at > now() - interval '1 hour'",
    )
    .bind(u.id)
    .bind(req.reported_user_id)
    .fetch_one(&state.db)
    .await?;

    let attach = state.flags.get(&state.db, "report_attach_messages").await?;
    let (attach_on, max_msgs) = match &attach {
        Some(f) if f.enabled => (true, f.config.get("count").and_then(|v| v.as_u64()).unwrap_or(20) as usize),
        _ => (false, 0),
    };
    let messages: Option<Value> = if attach_on && !req.messages.is_empty() {
        let start = req.messages.len().saturating_sub(max_msgs);
        Some(json!(req.messages[start..]
            .iter()
            .map(|m| json!({
                "from": if m.from == "me" { "reporter" } else { "reported" },
                "text": m.text.chars().take(1000).collect::<String>(),
                "at": m.at,
            }))
            .collect::<Vec<_>>()))
    } else {
        None
    };
    let details = req.details.as_ref().map(|d| d.chars().take(1000).collect::<String>());

    let id = Uuid::new_v4();
    if dup.0 == 0 {
        sqlx::query(
            "INSERT INTO reports (id, room_id, reporter, reported, reason, details, messages, due_at)
             VALUES ($1, $2, $3, $4, $5, $6, $7, $8)",
        )
        .bind(id)
        .bind(&req.room_id)
        .bind(u.id)
        .bind(req.reported_user_id)
        .bind(&req.reason)
        .bind(details)
        .bind(messages)
        .bind(Utc::now() + Duration::hours(due_hours(&req.reason)))
        .execute(&state.db)
        .await?;
        // One report alone could be a grudge, so it pauses the other person only
        // for the most serious reasons, or once two different people report them
        // within a day. A paused or banned reporter can't pause anyone.
        let reporters = independent_reporters(&state, req.reported_user_id).await?;
        // A severe reason pauses at once only when the reporter has some
        // standing: an account older than a day whose reports haven't been
        // thrown out lately. Otherwise a new throwaway account and a made-up
        // transcript could take anyone off the app. Their report still goes to
        // the front of the queue (24-hour due time).
        let dismissed: (i64,) = sqlx::query_as(
            "SELECT count(*) FROM reports WHERE reporter = $1 AND status = 'dismissed' AND resolved_at > now() - interval '30 days'",
        )
        .bind(u.id)
        .fetch_one(&state.db)
        .await?;
        let trusted = u.created_at < Utc::now() - Duration::hours(TRUSTED_REPORTER_HOURS) && dismissed.0 == 0;
        let severe_now = PAUSE_NOW_REASONS.contains(&req.reason.as_str()) && trusted;
        if u.status == "active" && (severe_now || reporters >= 2) {
            sqlx::query("UPDATE users SET status = 'paused' WHERE id = $1 AND status = 'active'")
                .bind(req.reported_user_id)
                .execute(&state.db)
                .await?;
            state.matcher.cancel(req.reported_user_id);
            crate::routes::matching::end_open_chats(&state, req.reported_user_id, "paused").await?;
            leave_all_rooms(&state, req.reported_user_id).await;
        }
    }
    // Reporting ends the chat there and then, so the person reported can't
    // charge the reporter a skip by saying the reporter left first.
    if let Some(room) = &req.room_id {
        sqlx::query(
            "UPDATE match_log SET ended_at = now(), ended_by = $2, end_reason = 'report'
             WHERE room_id = $1 AND ended_at IS NULL AND (user_a = $2 OR user_b = $2)",
        )
        .bind(room)
        .bind(u.id)
        .execute(&state.db)
        .await?;
    }
    if req.also_block {
        block(&state, u.id, req.reported_user_id).await?;
    }
    Ok(Json(json!({ "reported": true, "id": id, "blocked": req.also_block })))
}

/// People who reported this user in the last day and count towards a pause:
/// accounts on the same phone count once, and at least one of them must be a
/// trusted reporter. Two throwaway numbers on one phone can't pause anyone.
async fn independent_reporters(state: &AppState, reported: Uuid) -> AppResult<i64> {
    let rows: Vec<(Uuid, chrono::DateTime<Utc>, Vec<String>, i64)> = sqlx::query_as(
        "SELECT r.reporter, u.created_at,
                COALESCE(array_agg(DISTINCT d.device_id) FILTER (WHERE d.device_id IS NOT NULL), '{}'),
                (SELECT count(*) FROM reports x WHERE x.reporter = r.reporter AND x.status = 'dismissed'
                   AND x.resolved_at > now() - interval '30 days')
           FROM reports r JOIN users u ON u.id = r.reporter LEFT JOIN devices d ON d.user_id = r.reporter
          WHERE r.reported = $1 AND r.status = 'open' AND r.created_at > now() - interval '24 hours'
          GROUP BY r.reporter, u.created_at",
    )
    .bind(reported)
    .fetch_all(&state.db)
    .await?;
    let mut seen: Vec<String> = Vec::new();
    let mut count = 0;
    let mut any_trusted = false;
    for (_, created, devices, dismissed) in rows {
        if devices.iter().any(|d| seen.contains(d)) {
            continue;
        }
        seen.extend(devices);
        count += 1;
        any_trusted |= created < Utc::now() - Duration::hours(TRUSTED_REPORTER_HOURS) && dismissed == 0;
    }
    Ok(if any_trusted { count } else { 0 })
}

async fn block(state: &AppState, me: Uuid, other: Uuid) -> AppResult<()> {
    sqlx::query("INSERT INTO blocks (blocker, blocked) SELECT $1, $2 WHERE EXISTS (SELECT 1 FROM users WHERE id = $2) ON CONFLICT DO NOTHING")
        .bind(me)
        .bind(other)
        .execute(&state.db)
        .await?;
    let (a, b) = if me < other { (me, other) } else { (other, me) };
    sqlx::query("DELETE FROM friends WHERE user_a = $1 AND user_b = $2").bind(a).bind(b).execute(&state.db).await?;
    sqlx::query("DELETE FROM friend_requests WHERE (from_user = $1 AND to_user = $2) OR (from_user = $2 AND to_user = $1)")
        .bind(me)
        .bind(other)
        .execute(&state.db)
        .await?;
    close_friend_room(state, a, b);
    Ok(())
}

/// Takes someone out of every group, voice and creator room (a pause or ban).
pub async fn leave_all_rooms(state: &AppState, user: Uuid) {
    for (room, was_host) in state.room_hub.remove_everywhere(user) {
        let _ = state.rooms.remove_participant(&room, &user.to_string()).await;
        if was_host {
            let _ = sqlx::query("UPDATE room_log SET ended_at = now() WHERE room_id = $1").bind(&room).execute(&state.db).await;
            let _ = state.rooms.delete_room(&room).await;
        }
    }
}

/// Take down the private room two friends share, so a block or unfriend ends a
/// chat that's still open and an old token can't rejoin it.
pub fn close_friend_room(state: &AppState, a: Uuid, b: Uuid) {
    let (x, y) = if a < b { (a, b) } else { (b, a) };
    let room = friend_room(x, y);
    let rooms = state.rooms.clone();
    tokio::spawn(async move {
        let _ = rooms.delete_room(&room).await;
    });
}

pub fn friend_room(x: Uuid, y: Uuid) -> String {
    format!("f_{}_{}", x.simple(), y.simple())
}

#[derive(Debug, Deserialize)]
pub struct BlockRequest {
    pub user_id: Uuid,
}

pub async fn create_block(
    State(state): State<AppState>,
    ActiveUser(u): ActiveUser,
    AppJson(req): AppJson<BlockRequest>,
) -> AppResult<Json<Value>> {
    if req.user_id == u.id {
        return Err(AppError::bad_request("self_block", "You can't block yourself."));
    }
    block(&state, u.id, req.user_id).await?;
    Ok(Json(json!({ "blocked": true })))
}

pub async fn list_blocks(State(state): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<Value>> {
    let rows: Vec<(Uuid, Option<String>, chrono::DateTime<Utc>)> = sqlx::query_as(
        "SELECT b.blocked, u.nickname, b.created_at FROM blocks b JOIN users u ON u.id = b.blocked WHERE b.blocker = $1 ORDER BY b.created_at DESC",
    )
    .bind(u.id)
    .fetch_all(&state.db)
    .await?;
    Ok(Json(json!({
        "blocks": rows.into_iter().map(|(id, n, at)| json!({"user_id": id, "nickname": n, "at": at})).collect::<Vec<_>>()
    })))
}

pub async fn delete_block(
    State(state): State<AppState>,
    AuthUser(u): AuthUser,
    Path(other): Path<Uuid>,
) -> AppResult<Json<Value>> {
    sqlx::query("DELETE FROM blocks WHERE blocker = $1 AND blocked = $2").bind(u.id).bind(other).execute(&state.db).await?;
    Ok(Json(json!({ "unblocked": true })))
}

#[derive(Debug, Deserialize)]
pub struct GrievanceRequest {
    pub contact: String,
    #[serde(default = "other")]
    pub category: String,
    pub message: String,
}

fn other() -> String {
    "other".into()
}

/// Insert a grievance (from the app or the public web form).
pub async fn file_grievance(state: &AppState, user: Option<Uuid>, req: &GrievanceRequest) -> AppResult<Uuid> {
    let contact = req.contact.trim();
    let message = req.message.trim();
    if [contact, message, req.category.as_str()].iter().any(|t| t.contains('\0')) {
        return Err(AppError::bad_request("bad_message", "Remove the unusual characters and try again."));
    }
    if contact.is_empty() || contact.len() > 120 {
        return Err(AppError::bad_request("bad_contact", "Give an email or phone number we can reply to."));
    }
    if message.len() < 10 || message.len() > 4000 {
        return Err(AppError::bad_request("bad_message", "Describe the problem in 10 to 4000 characters."));
    }
    let id = Uuid::new_v4();
    sqlx::query("INSERT INTO grievances (id, user_id, contact, category, message) VALUES ($1, $2, $3, $4, $5)")
        .bind(id)
        .bind(user)
        .bind(contact)
        .bind(req.category.chars().take(40).collect::<String>())
        .bind(message)
        .execute(&state.db)
        .await?;
    Ok(id)
}

pub async fn create_grievance(
    State(state): State<AppState>,
    AuthUser(u): AuthUser,
    AppJson(req): AppJson<GrievanceRequest>,
) -> AppResult<Json<Value>> {
    if !state.limiter.check(&format!("grievance:{}", u.id), 5, std::time::Duration::from_secs(3600)) {
        return Err(AppError::too_many("grievance_limit", "You've sent several already. We'll reply to those first.", Some(3600)));
    }
    let id = file_grievance(&state, Some(u.id), &req).await?;
    Ok(Json(json!({ "id": id, "acknowledge_within_hours": 24, "resolve_within_days": 15 })))
}

/// Used by the friend and nickname flows to refuse contact details.
pub fn clean_or_reject(text: &str) -> AppResult<()> {
    check_text(text).map_err(|_| AppError::bad_request("filtered", "Keep it kind, and don't share contact details or links."))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn due_times() {
        assert_eq!(due_hours("nudity"), 24);
        assert_eq!(due_hours("under_18"), 24);
        assert_eq!(due_hours("spam"), 72);
    }
}
