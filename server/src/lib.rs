//! Tapri server: sign-in, matching, LiveKit tokens, flags, safety and admin.
//! Chat messages never pass through or get stored here; they travel over
//! LiveKit data packets between the two phones.

pub mod auth;
pub mod billing;
pub mod buddy;
pub mod config;
pub mod crypto;
pub mod error;
pub mod flags;
pub mod livekit;
pub mod matching;
pub mod otp;
pub mod routes;
pub mod state;
pub mod validate;

use std::time::Duration;

use axum::http::{header, HeaderValue, Method};
use axum::Router;
use tower_http::cors::{AllowOrigin, Any, CorsLayer};
use tower_http::limit::RequestBodyLimitLayer;
use tower_http::services::ServeDir;
use tower_http::trace::TraceLayer;

use crate::state::AppState;

pub fn build_app(state: AppState) -> Router {
    let cors = if state.cfg.cors_origin == "*" {
        CorsLayer::new().allow_origin(Any)
    } else {
        CorsLayer::new().allow_origin(AllowOrigin::exact(
            HeaderValue::from_str(&state.cfg.cors_origin).unwrap_or(HeaderValue::from_static("null")),
        ))
    }
    .allow_methods([Method::GET, Method::POST, Method::PUT, Method::PATCH, Method::DELETE])
    .allow_headers([header::AUTHORIZATION, header::CONTENT_TYPE]);

    let static_dir = std::env::var("STATIC_DIR").unwrap_or_else(|_| concat!(env!("CARGO_MANIFEST_DIR"), "/static").into());
    routes::router()
        .nest_service("/admin", ServeDir::new(format!("{static_dir}/admin")).append_index_html_on_directories(true))
        .layer(RequestBodyLimitLayer::new(256 * 1024))
        .layer(cors)
        .layer(TraceLayer::new_for_http())
        .with_state(state)
}

/// Deletes what the retention table says must go: match log and handled reports
/// after 90 days, used OTP rows after a day, expired friend requests after 7 days.
pub async fn run_retention(db: &sqlx::PgPool) -> Result<(), sqlx::Error> {
    sqlx::query("DELETE FROM match_log WHERE started_at < now() - interval '90 days'").execute(db).await?;
    sqlx::query("DELETE FROM reports WHERE status <> 'open' AND resolved_at < now() - interval '90 days'").execute(db).await?;
    sqlx::query("DELETE FROM otp_codes WHERE window_start < now() - interval '1 day'").execute(db).await?;
    sqlx::query("DELETE FROM friend_requests WHERE created_at < now() - interval '7 days'").execute(db).await?;
    sqlx::query("DELETE FROM daily_usage WHERE day < (now() - interval '30 days')::date").execute(db).await?;
    sqlx::query("UPDATE match_log SET ended_at = now(), end_reason = 'timeout' WHERE ended_at IS NULL AND started_at < now() - interval '6 hours'")
        .execute(db)
        .await?;
    Ok(())
}

pub fn spawn_retention(db: sqlx::PgPool) {
    tokio::spawn(async move {
        let mut tick = tokio::time::interval(Duration::from_secs(3600));
        loop {
            tick.tick().await;
            if let Err(e) = run_retention(&db).await {
                tracing::warn!(error = %e, "retention job failed");
            }
        }
    });
}
