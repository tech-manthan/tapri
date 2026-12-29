//! Tapri server: sign-in, matching, LiveKit tokens, flags, safety and admin.
//! Chat messages never pass through or get stored here; they travel over
//! LiveKit data packets between the two phones.

pub mod auth;
pub mod billing;
pub mod buddy;
pub mod client_ip;
pub mod config;
pub mod crypto;
pub mod error;
pub mod flags;
pub mod games;
pub mod livekit;
pub mod matching;
pub mod otp;
pub mod routes;
pub mod serve;
pub mod ssv;
pub mod state;
pub mod validate;

use std::time::Duration;

use axum::http::{header, HeaderValue, Method};
use axum::Router;
use tower_http::cors::{AllowOrigin, Any, CorsLayer};
use tower_http::limit::RequestBodyLimitLayer;
use tower_http::set_header::SetResponseHeaderLayer;
use tower_http::services::ServeDir;
use tower_http::trace::TraceLayer;

use crate::state::AppState;

/// HTTP client for calls to LiveKit, MSG91, Google Play and Google's AdMob
/// keys. With no time limit, one slow service would hold requests open and use
/// up the database pool behind them.
pub fn http_client() -> reqwest::Client {
    reqwest::Client::builder()
        .connect_timeout(Duration::from_secs(5))
        .timeout(Duration::from_secs(10))
        .build()
        .expect("http client")
}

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
        // A request that takes this long is stuck or someone holding a
        // connection open on purpose; let it go.
        .layer(tower_http::timeout::TimeoutLayer::with_status_code(axum::http::StatusCode::REQUEST_TIMEOUT, Duration::from_secs(20)))
        // Browser hardening for the web pages and the admin dashboard; harmless
        // for the app's JSON calls.
        .layer(SetResponseHeaderLayer::overriding(header::X_CONTENT_TYPE_OPTIONS, HeaderValue::from_static("nosniff")))
        .layer(SetResponseHeaderLayer::overriding(header::X_FRAME_OPTIONS, HeaderValue::from_static("DENY")))
        .layer(SetResponseHeaderLayer::overriding(header::REFERRER_POLICY, HeaderValue::from_static("no-referrer")))
        .layer(SetResponseHeaderLayer::if_not_present(
            header::CONTENT_SECURITY_POLICY,
            HeaderValue::from_static(
                "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; frame-ancestors 'none'; base-uri 'none'; form-action 'self'",
            ),
        ))
        .layer(SetResponseHeaderLayer::if_not_present(header::CACHE_CONTROL, HeaderValue::from_static("no-store")))
        .layer(cors)
        .layer(TraceLayer::new_for_http())
        .with_state(state)
}

/// Deletes what the retention table says must go: match log and handled reports
/// after 90 days, used OTP rows after a day, expired friend requests after 7 days.
pub async fn run_retention(db: &sqlx::PgPool) -> Result<(), sqlx::Error> {
    sqlx::query("DELETE FROM match_log WHERE started_at < now() - interval '90 days'").execute(db).await?;
    sqlx::query("DELETE FROM reports WHERE status <> 'open' AND resolved_at < now() - interval '90 days'").execute(db).await?;
    // Report transcripts are for review only. Even if nobody handles a report,
    // its messages go after 30 days (the privacy page promises a short keep).
    sqlx::query("UPDATE reports SET messages = NULL WHERE messages IS NOT NULL AND created_at < now() - interval '30 days'").execute(db).await?;
    sqlx::query("DELETE FROM otp_codes WHERE window_start < now() - interval '1 day'").execute(db).await?;
    sqlx::query("DELETE FROM friend_requests WHERE created_at < now() - interval '7 days'").execute(db).await?;
    sqlx::query("DELETE FROM daily_usage WHERE day < (now() - interval '30 days')::date").execute(db).await?;
    sqlx::query("DELETE FROM account_deletions WHERE deleted_at < now() - interval '30 days'").execute(db).await?;
    // Verification selfies are deleted once decided; undecided ones after 7 days.
    sqlx::query("UPDATE verification_requests SET photo = NULL, status = 'rejected', decided_at = now() WHERE status IN ('started', 'pending') AND created_at < now() - interval '7 days'")
        .execute(db)
        .await?;
    sqlx::query("DELETE FROM reconnect_requests WHERE created_at < now() - interval '1 hour'").execute(db).await?;
    sqlx::query("DELETE FROM room_members WHERE joined_at < now() - interval '90 days'").execute(db).await?;
    sqlx::query("DELETE FROM room_log WHERE created_at < now() - interval '90 days'").execute(db).await?;
    sqlx::query("DELETE FROM photo_log WHERE created_at < now() - interval '30 days'").execute(db).await?;
    sqlx::query("DELETE FROM game_rewards WHERE created_at < now() - interval '90 days'").execute(db).await?;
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
