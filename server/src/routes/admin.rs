//! Admin API used by the dashboard at /admin. Protected by ADMIN_TOKEN.

use axum::extract::{Path, Query, State};
use axum::Json;
use chrono::{DateTime, Duration, Utc};
use serde::Deserialize;
use serde_json::{json, Value};
use uuid::Uuid;

use crate::auth::Admin;
use crate::error::{AppError, AppJson, AppResult};
use crate::flags::Flag;
use crate::state::AppState;

pub async fn list_flags(State(state): State<AppState>, _: Admin) -> AppResult<Json<Value>> {
    let flags: Vec<Flag> = sqlx::query_as(
        "SELECT key, description, enabled, tier, rollout_percent, regions, allow_users, requires_verified, min_karma, config, phase
           FROM feature_flags ORDER BY phase, key",
    )
    .fetch_all(&state.db)
    .await?;
    Ok(Json(json!({ "flags": flags })))
}

#[derive(Debug, Deserialize)]
pub struct FlagPatch {
    pub enabled: Option<bool>,
    pub tier: Option<String>,
    pub rollout_percent: Option<i32>,
    pub regions: Option<Vec<String>>,
    pub allow_users: Option<Vec<Uuid>>,
    pub requires_verified: Option<bool>,
    pub min_karma: Option<i32>,
    pub config: Option<Value>,
}

pub async fn update_flag(
    State(state): State<AppState>,
    admin: Admin,
    Path(key): Path<String>,
    AppJson(p): AppJson<FlagPatch>,
) -> AppResult<Json<Value>> {
    if let Some(t) = &p.tier {
        if !["free", "plus", "coins", "internal"].contains(&t.as_str()) {
            return Err(AppError::bad_request("bad_tier", "Tier must be free, plus, coins or internal."));
        }
    }
    if let Some(r) = p.rollout_percent {
        if !(0..=100).contains(&r) {
            return Err(AppError::bad_request("bad_rollout", "Rollout is 0 to 100."));
        }
    }
    if let Some(c) = &p.config {
        if !c.is_object() {
            return Err(AppError::bad_request("bad_config", "Config must be a JSON object."));
        }
    }
    let row: Option<Flag> = sqlx::query_as(
        "UPDATE feature_flags SET
            enabled = COALESCE($2, enabled),
            tier = COALESCE($3, tier),
            rollout_percent = COALESCE($4, rollout_percent),
            regions = COALESCE($5, regions),
            allow_users = COALESCE($6, allow_users),
            requires_verified = COALESCE($7, requires_verified),
            min_karma = COALESCE($8, min_karma),
            config = COALESCE($9, config),
            updated_at = now()
         WHERE key = $1
         RETURNING key, description, enabled, tier, rollout_percent, regions, allow_users, requires_verified, min_karma, config, phase",
    )
    .bind(&key)
    .bind(p.enabled)
    .bind(&p.tier)
    .bind(p.rollout_percent)
    .bind(&p.regions)
    .bind(&p.allow_users)
    .bind(p.requires_verified)
    .bind(p.min_karma)
    .bind(&p.config)
    .fetch_optional(&state.db)
    .await?;
    state.flags.invalidate();
    match row {
        Some(f) => {
            admin.audit(&state, "update_flag", Some(key.clone()), json!({ "enabled": f.enabled, "tier": f.tier, "rollout_percent": f.rollout_percent, "config": f.config })).await;
            Ok(Json(json!({ "flag": f })))
        }
        None => Err(AppError::not_found("No such flag.")),
    }
}

#[derive(Debug, Deserialize)]
pub struct ReportQuery {
    #[serde(default = "open")]
    pub status: String,
}
fn open() -> String {
    "open".into()
}

#[derive(sqlx::FromRow, serde::Serialize)]
struct ReportRow {
    id: Uuid,
    room_id: Option<String>,
    reporter: Uuid,
    reported: Uuid,
    reported_nickname: Option<String>,
    reported_karma: Option<i32>,
    previous_reports: Option<i64>,
    reason: String,
    details: Option<String>,
    messages: Option<Value>,
    status: String,
    created_at: DateTime<Utc>,
    due_at: DateTime<Utc>,
    resolution: Option<String>,
}

pub async fn list_reports(State(state): State<AppState>, admin: Admin, Query(q): Query<ReportQuery>) -> AppResult<Json<Value>> {
    let rows: Vec<ReportRow> = sqlx::query_as(
        "SELECT r.id, r.room_id, r.reporter, r.reported, u.nickname AS reported_nickname, u.karma AS reported_karma,
                (SELECT count(*) FROM reports x WHERE x.reported = r.reported AND x.id <> r.id) AS previous_reports,
                r.reason, r.details, r.messages, r.status, r.created_at, r.due_at, r.resolution
           FROM reports r LEFT JOIN users u ON u.id = r.reported
          WHERE r.status = $1
          ORDER BY r.due_at ASC
          LIMIT 200",
    )
    .bind(&q.status)
    .fetch_all(&state.db)
    .await?;
    // Reading transcripts is itself worth a line in the log.
    admin.audit(&state, "view_reports", None, json!({ "status": q.status, "count": rows.len() })).await;
    Ok(Json(json!({ "reports": rows, "now": Utc::now() })))
}

#[derive(Debug, Deserialize)]
pub struct Resolve {
    /// dismiss | warn | ban
    pub action: String,
    /// For ban: days, or none for permanent.
    pub ban_days: Option<i64>,
    pub note: Option<String>,
}

/// Ban a user: by account, phone hash and every device they used.
pub async fn ban_user(state: &AppState, user: Uuid, reason: &str, days: Option<i64>, by: &str) -> AppResult<()> {
    let expires = days.map(|d| Utc::now() + Duration::days(d));
    let mut tx = state.db.begin().await?;
    let phone: Option<(Option<Vec<u8>>,)> = sqlx::query_as("SELECT phone_hash FROM users WHERE id = $1")
        .bind(user)
        .fetch_optional(&mut *tx)
        .await?;
    let phone = phone.and_then(|p| p.0);
    sqlx::query("INSERT INTO bans (id, phone_hash, user_id, reason, expires_at, created_by) VALUES ($1, $2, $3, $4, $5, $6)")
        .bind(Uuid::new_v4())
        .bind(&phone)
        .bind(user)
        .bind(reason)
        .bind(expires)
        .bind(by)
        .execute(&mut *tx)
        .await?;
    let devices: Vec<(String,)> = sqlx::query_as("SELECT device_id FROM devices WHERE user_id = $1").bind(user).fetch_all(&mut *tx).await?;
    for (d,) in devices {
        sqlx::query("INSERT INTO bans (id, device_id, user_id, reason, expires_at, created_by) VALUES ($1, $2, $3, $4, $5, $6)")
            .bind(Uuid::new_v4())
            .bind(d)
            .bind(user)
            .bind(reason)
            .bind(expires)
            .bind(by)
            .execute(&mut *tx)
            .await?;
    }
    sqlx::query("UPDATE users SET status = 'banned', token_version = token_version + 1 WHERE id = $1")
        .bind(user)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    state.matcher.cancel(user);
    state.presence.remove(user);
    // A ban ends any chat they're in right now, not just future ones.
    crate::routes::matching::end_open_chats(state, user, "banned").await?;
    crate::routes::safety::leave_all_rooms(state, user).await;
    Ok(())
}

pub async fn resolve_report(
    State(state): State<AppState>,
    admin: Admin,
    Path(id): Path<Uuid>,
    AppJson(r): AppJson<Resolve>,
) -> AppResult<Json<Value>> {
    let rep: Option<(Uuid, String, String)> = sqlx::query_as("SELECT reported, reason, status FROM reports WHERE id = $1")
        .bind(id)
        .fetch_optional(&state.db)
        .await?;
    let Some((reported, reason, status)) = rep else { return Err(AppError::not_found("No such report.")) };
    if status != "open" {
        return Err(AppError::bad_request("already_resolved", "This report was already handled."));
    }
    let new_status = match r.action.as_str() {
        "dismiss" => "dismissed",
        "warn" | "ban" => "actioned",
        _ => return Err(AppError::bad_request("bad_action", "Action must be dismiss, warn or ban.")),
    };
    match r.action.as_str() {
        "ban" => ban_user(&state, reported, &reason, r.ban_days, "admin").await?,
        "warn" => {
            sqlx::query("UPDATE users SET karma = GREATEST(karma - 15, 0) WHERE id = $1").bind(reported).execute(&state.db).await?;
        }
        _ => {}
    }
    // Messages are only kept while the report is open; clear them on resolution.
    sqlx::query(
        "UPDATE reports SET status = $2, resolution = $3, resolved_at = now(), resolved_by = 'admin', messages = NULL WHERE id = $1",
    )
    .bind(id)
    .bind(new_status)
    .bind(r.note.as_deref().unwrap_or(&r.action))
    .execute(&state.db)
    .await?;
    // Un-pause the reported user when nothing else is open against them and they weren't banned.
    sqlx::query(
        "UPDATE users SET status = 'active' WHERE id = $1 AND status = 'paused'
           AND NOT EXISTS (SELECT 1 FROM reports WHERE reported = $1 AND status = 'open')",
    )
    .bind(reported)
    .execute(&state.db)
    .await?;
    admin.audit(&state, "resolve_report", Some(id.to_string()), json!({ "action": r.action, "reported": reported, "ban_days": r.ban_days })).await;
    Ok(Json(json!({ "status": new_status })))
}

pub async fn list_bans(State(state): State<AppState>, _: Admin) -> AppResult<Json<Value>> {
    let rows: Vec<(Uuid, Option<Uuid>, bool, Option<String>, String, DateTime<Utc>, Option<DateTime<Utc>>, String)> = sqlx::query_as(
        "SELECT id, user_id, phone_hash IS NOT NULL, device_id, reason, created_at, expires_at, created_by
           FROM bans WHERE expires_at IS NULL OR expires_at > now() ORDER BY created_at DESC LIMIT 500",
    )
    .fetch_all(&state.db)
    .await?;
    Ok(Json(json!({ "bans": rows.into_iter().map(|r| json!({
        "id": r.0, "user_id": r.1, "by_phone": r.2, "device_id": r.3, "reason": r.4,
        "created_at": r.5, "expires_at": r.6, "created_by": r.7
    })).collect::<Vec<_>>() })))
}

/// Lift every ban for this user (account, phone and devices).
pub async fn unban_user(State(state): State<AppState>, admin: Admin, Path(user): Path<Uuid>) -> AppResult<Json<Value>> {
    let reason: Option<(String,)> = sqlx::query_as("SELECT reason FROM bans WHERE user_id = $1 AND reason = 'under_18' LIMIT 1")
        .bind(user)
        .fetch_optional(&state.db)
        .await?;
    if reason.is_some() {
        return Err(AppError::bad_request("under_18", "Under-18 bans can't be lifted here."));
    }
    let n = sqlx::query("DELETE FROM bans WHERE user_id = $1").bind(user).execute(&state.db).await?.rows_affected();
    sqlx::query("UPDATE users SET status = 'active' WHERE id = $1 AND status = 'banned'").bind(user).execute(&state.db).await?;
    admin.audit(&state, "unban", Some(user.to_string()), json!({ "lifted": n })).await;
    Ok(Json(json!({ "lifted": n })))
}

pub async fn list_grievances(State(state): State<AppState>, admin: Admin) -> AppResult<Json<Value>> {
    let rows: Vec<(Uuid, String, String, String, String, DateTime<Utc>)> = sqlx::query_as(
        "SELECT id, contact, category, message, status, created_at FROM grievances
          WHERE status <> 'resolved' ORDER BY created_at ASC LIMIT 200",
    )
    .fetch_all(&state.db)
    .await?;
    admin.audit(&state, "view_grievances", None, json!({ "count": rows.len() })).await;
    Ok(Json(json!({ "grievances": rows.into_iter().map(|r| json!({
        "id": r.0, "contact": r.1, "category": r.2, "message": r.3, "status": r.4, "created_at": r.5,
        "acknowledge_by": r.5 + Duration::hours(24), "resolve_by": r.5 + Duration::days(15)
    })).collect::<Vec<_>>() })))
}

#[derive(Debug, Deserialize)]
pub struct GrievanceUpdate {
    /// acknowledged | resolved
    pub status: String,
    pub resolution: Option<String>,
}

pub async fn update_grievance(
    State(state): State<AppState>,
    admin: Admin,
    Path(id): Path<Uuid>,
    AppJson(g): AppJson<GrievanceUpdate>,
) -> AppResult<Json<Value>> {
    let q = match g.status.as_str() {
        "acknowledged" => "UPDATE grievances SET status = 'acknowledged', acknowledged_at = now() WHERE id = $1",
        "resolved" => "UPDATE grievances SET status = 'resolved', resolved_at = now(), resolution = $2,
                         acknowledged_at = COALESCE(acknowledged_at, now()) WHERE id = $1",
        _ => return Err(AppError::bad_request("bad_status", "Status must be acknowledged or resolved.")),
    };
    let n = sqlx::query(q).bind(id).bind(&g.resolution).execute(&state.db).await?.rows_affected();
    if n == 0 {
        return Err(AppError::not_found("No such grievance."));
    }
    admin.audit(&state, "update_grievance", Some(id.to_string()), json!({ "status": g.status })).await;
    Ok(Json(json!({ "status": g.status })))
}

pub async fn stats(State(state): State<AppState>, _: Admin) -> AppResult<Json<Value>> {
    let one = |q: &'static str| {
        let db = state.db.clone();
        async move { sqlx::query_as::<_, (i64,)>(q).fetch_one(&db).await.map(|r| r.0) }
    };
    Ok(Json(json!({
        "online_now": state.presence.online(),
        "waiting_now": state.matcher.waiting_count(),
        "users_total": one("SELECT count(*) FROM users WHERE status IN ('active','paused')").await?,
        "signups_today": one("SELECT count(*) FROM users WHERE created_at > date_trunc('day', now() AT TIME ZONE 'Asia/Kolkata') AT TIME ZONE 'Asia/Kolkata'").await?,
        "chats_today": one("SELECT count(*) FROM match_log WHERE started_at > date_trunc('day', now() AT TIME ZONE 'Asia/Kolkata') AT TIME ZONE 'Asia/Kolkata'").await?,
        "plus_users": one("SELECT count(*) FROM users WHERE tier = 'plus' AND plus_until > now()").await?,
        "open_reports": one("SELECT count(*) FROM reports WHERE status = 'open'").await?,
        "overdue_reports": one("SELECT count(*) FROM reports WHERE status = 'open' AND due_at < now()").await?,
        "open_grievances": one("SELECT count(*) FROM grievances WHERE status <> 'resolved'").await?,
        "active_bans": one("SELECT count(*) FROM bans WHERE expires_at IS NULL OR expires_at > now()").await?,
    })))
}
