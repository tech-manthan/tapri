use std::sync::Arc;

use sqlx::postgres::PgPoolOptions;
use tapri_server::billing::{DevVerifier, GooglePlayVerifier, PurchaseVerifier, ServiceAccountTokens};
use tapri_server::buddy::ScriptedBuddy;
use tapri_server::config::Config;
use tapri_server::livekit::HttpRoomService;
use tapri_server::otp::{DevOtpSender, Msg91Sender, OtpSender};
use tapri_server::state::AppState;

#[tokio::main]
async fn main() {
    tracing_subscriber::fmt()
        .with_env_filter(tracing_subscriber::EnvFilter::try_from_default_env().unwrap_or_else(|_| "info,tower_http=info".into()))
        .init();
    let cfg = Config::from_env();
    cfg.assert_prod_ready();

    let db = PgPoolOptions::new()
        .max_connections(20)
        .connect(&cfg.database_url)
        .await
        .expect("connect to Postgres");
    sqlx::migrate!("./migrations").run(&db).await.expect("run migrations");

    let otp: Arc<dyn OtpSender> = match cfg.otp_provider.as_str() {
        "msg91" => Arc::new(Msg91Sender { auth_key: cfg.msg91_auth_key.clone(), template_id: cfg.msg91_template_id.clone(), client: tapri_server::http_client() }),
        "dev" => {
            tracing::warn!("OTP_PROVIDER=dev: every code is {}", cfg.dev_otp_code);
            Arc::new(DevOtpSender { code: cfg.dev_otp_code.clone() })
        }
        other => panic!("unknown OTP_PROVIDER {other}"),
    };
    let rooms = Arc::new(HttpRoomService { base_url: cfg.livekit_http_url.clone(), minter: tapri_server::livekit::TokenMinter::new(&cfg.livekit_api_key, &cfg.livekit_api_secret), client: tapri_server::http_client() });
    // Google Play checks need a service account; without one only test tokens work, outside prod.
    let billing: Arc<dyn PurchaseVerifier> = match std::env::var("GOOGLE_PLAY_SERVICE_ACCOUNT_JSON") {
        Ok(path) if !path.is_empty() => {
            let json = std::fs::read_to_string(&path).expect("read GOOGLE_PLAY_SERVICE_ACCOUNT_JSON");
            let client = tapri_server::http_client();
            let tokens = ServiceAccountTokens::from_json(&json, client.clone()).expect("Google Play service account");
            Arc::new(GooglePlayVerifier {
                package: std::env::var("ANDROID_PACKAGE").unwrap_or_else(|_| "in.tapri.tapri".into()),
                base_url: "https://androidpublisher.googleapis.com".into(),
                tokens: Arc::new(tokens),
                client,
            })
        }
        _ => Arc::new(DevVerifier { allow: cfg.allows_dev_shortcuts() }),
    };
    let bind = cfg.bind_addr.clone();
    // Behind our proxy every connection comes from the proxy, so the
    // per-address cap only applies when the server faces the internet itself.
    let limits = tapri_server::serve::Limits { per_ip: (!cfg.trust_proxy).then_some(64), ..Default::default() };
    let state = AppState::new(db.clone(), cfg, otp, rooms, Arc::new(ScriptedBuddy), billing);

    tapri_server::billing::spawn_refund_sweep(db.clone(), state.billing.clone());
    tapri_server::spawn_retention(db);
    tapri_server::routes::rooms::spawn_room_guard(state.clone());
    let app = tapri_server::build_app(state);
    let listener = tokio::net::TcpListener::bind(&bind).await.expect("bind");
    tracing::info!("Tapri server on {bind}");
    tapri_server::serve::serve(listener, app, limits).await;
}
