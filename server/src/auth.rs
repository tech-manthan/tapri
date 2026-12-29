//! App session tokens and the request extractors for signed-in users and admins.

use axum::extract::FromRequestParts;
use axum::http::request::Parts;
use chrono::{DateTime, Utc};
use jsonwebtoken::{decode, encode, DecodingKey, EncodingKey, Header, Validation};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::crypto::ct_eq;
use crate::error::AppError;
use crate::flags::FlagSubject;
use crate::state::AppState;

const SESSION_DAYS: i64 = 30;

#[derive(Debug, Serialize, Deserialize)]
struct SessionClaims {
    sub: Uuid,
    ver: i32,
    exp: i64,
    iat: i64,
}

pub fn issue_session(secret: &str, user: Uuid, token_version: i32) -> String {
    let now = Utc::now().timestamp();
    encode(
        &Header::default(),
        &SessionClaims { sub: user, ver: token_version, iat: now, exp: now + SESSION_DAYS * 86400 },
        &EncodingKey::from_secret(secret.as_bytes()),
    )
    .expect("sign session")
}

fn read_session(secret: &str, token: &str) -> Option<(Uuid, i32)> {
    decode::<SessionClaims>(token, &DecodingKey::from_secret(secret.as_bytes()), &Validation::default())
        .ok()
        .map(|d| (d.claims.sub, d.claims.ver))
}

fn bearer(parts: &Parts) -> Option<&str> {
    parts.headers.get("authorization")?.to_str().ok()?.strip_prefix("Bearer ")
}

/// A user row as the API needs it.
#[derive(Debug, Clone, sqlx::FromRow)]
pub struct UserRow {
    pub id: Uuid,
    pub nickname: Option<String>,
    pub avatar: Option<String>,
    pub interests: Vec<String>,
    pub languages: Vec<String>,
    pub region: Option<String>,
    pub birth_year: Option<i32>,
    pub tier: String,
    pub plus_until: Option<DateTime<Utc>>,
    pub karma: i32,
    pub coins: i32,
    pub verified: bool,
    pub status: String,
    pub rules_version: Option<i32>,
    pub token_version: i32,
    pub created_at: DateTime<Utc>,
    pub chat_skin: Option<String>,
    pub profile_theme: Option<String>,
    pub creator_earnings: i32,
}

pub const USER_COLS: &str = "id, nickname, avatar, interests, languages, region, birth_year, tier, plus_until, karma, coins, verified, status, rules_version, token_version, created_at, chat_skin, profile_theme, creator_earnings";

impl UserRow {
    pub fn is_plus(&self) -> bool {
        self.tier == "plus" && self.plus_until.map(|t| t > Utc::now()).unwrap_or(false)
    }
    pub fn age(&self) -> Option<i32> {
        use chrono::Datelike;
        self.birth_year.map(|y| Utc::now().year() - y)
    }
}

/// Any signed-in user whose account isn't banned or deleted (may still be setting up).
pub struct AuthUser(pub UserRow);

/// A signed-in user who has finished sign-up (18+, rules accepted).
pub struct ActiveUser(pub UserRow);

impl FromRequestParts<AppState> for AuthUser {
    type Rejection = AppError;

    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> Result<Self, Self::Rejection> {
        let token = bearer(parts).ok_or_else(AppError::unauthorized)?;
        let (id, ver) = read_session(&state.cfg.jwt_secret, token).ok_or_else(AppError::unauthorized)?;
        let user: Option<UserRow> = sqlx::query_as(&format!("SELECT {USER_COLS} FROM users WHERE id = $1"))
            .bind(id)
            .fetch_optional(&state.db)
            .await?;
        let user = user.ok_or_else(AppError::unauthorized)?;
        if user.token_version != ver || user.status == "deleted" {
            return Err(AppError::unauthorized());
        }
        if user.status == "banned" {
            return Err(AppError::forbidden("banned", "This account is banned for breaking the community rules."));
        }
        state.presence.touch(user.id);
        Ok(AuthUser(user))
    }
}

impl FromRequestParts<AppState> for ActiveUser {
    type Rejection = AppError;

    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> Result<Self, Self::Rejection> {
        let AuthUser(user) = AuthUser::from_request_parts(parts, state).await?;
        if user.status == "pending" {
            return Err(AppError::forbidden("profile_incomplete", "Finish signing up first."));
        }
        if user.rules_version.unwrap_or(0) < state.cfg.rules_version {
            return Err(AppError::forbidden("rules_update", "Accept the updated community rules to continue."));
        }
        Ok(ActiveUser(user))
    }
}

/// The admin dashboard and admin API. Carries the caller's address for the
/// audit log.
pub struct Admin {
    pub ip: String,
}

impl Admin {
    /// Write one line to the admin audit log. A failure to log is logged, not
    /// fatal: the admin's action itself already happened.
    pub async fn audit(&self, state: &AppState, action: &str, target: Option<String>, detail: serde_json::Value) {
        if let Err(e) = sqlx::query("INSERT INTO admin_audit (id, ip, action, target, detail) VALUES ($1, $2, $3, $4, $5)")
            .bind(Uuid::new_v4())
            .bind(&self.ip)
            .bind(action)
            .bind(target)
            .bind(detail)
            .execute(&state.db)
            .await
        {
            tracing::error!(error = %e, action, "admin audit write failed");
        }
    }
}

impl FromRequestParts<AppState> for Admin {
    type Rejection = AppError;

    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> Result<Self, Self::Rejection> {
        let peer = parts.extensions.get::<axum::extract::ConnectInfo<std::net::SocketAddr>>().map(|c| c.0);
        let ip = crate::client_ip::from_parts(&parts.headers, peer, state.cfg.trust_proxy);
        let key = format!("admin-fail:{ip}");
        // Checked before the token, so a locked-out address learns nothing more.
        if state.limiter.count(&key, std::time::Duration::from_secs(900)) >= 10 {
            return Err(AppError::too_many("ip_limit", "Too many wrong admin tokens. Wait 15 minutes.", Some(900)));
        }
        match bearer(parts) {
            Some(token) if ct_eq(token, &state.cfg.admin_token) => Ok(Admin { ip }),
            _ => {
                state.limiter.check(&key, usize::MAX, std::time::Duration::from_secs(900));
                Err(AppError::unauthorized())
            }
        }
    }
}

/// Facts the flag rules need about a user.
pub async fn flag_subject(state: &AppState, u: &UserRow) -> Result<FlagSubject, AppError> {
    let open: (i64,) = sqlx::query_as("SELECT count(*) FROM reports WHERE reported = $1 AND status = 'open'")
        .bind(u.id)
        .fetch_one(&state.db)
        .await?;
    Ok(FlagSubject {
        user_id: u.id,
        is_plus: u.is_plus(),
        verified: u.verified,
        karma: u.karma,
        region: u.region.clone(),
        recently_reported: open.0 > 0,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn session_round_trip() {
        let id = Uuid::new_v4();
        let t = issue_session("secret-secret-secret-secret", id, 3);
        assert_eq!(read_session("secret-secret-secret-secret", &t), Some((id, 3)));
        assert_eq!(read_session("other-secret-other-secret", &t), None);
    }
}
