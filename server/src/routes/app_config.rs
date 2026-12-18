//! What the app loads at start: flags for this user, limits and moderation lists.

use axum::extract::State;
use axum::Json;
use serde_json::{json, Map, Value};

use crate::auth::{flag_subject, AuthUser};
use crate::error::AppResult;
use crate::flags::evaluate;
use crate::routes::matching::skips_left;
use crate::routes::me::me_view;
use crate::state::AppState;

pub async fn get_config(State(state): State<AppState>, AuthUser(u): AuthUser) -> AppResult<Json<Value>> {
    let subject = flag_subject(&state, &u).await?;
    let mut flags = Map::new();
    for f in state.flags.all(&state.db).await? {
        if f.tier == "internal" {
            continue;
        }
        flags.insert(f.key.clone(), serde_json::to_value(evaluate(&f, &subject)).expect("json"));
    }
    let extra_words = state
        .flags
        .get(&state.db, "report_attach_messages")
        .await?
        .map(|_| Value::Array(vec![]))
        .unwrap_or(Value::Array(vec![]));
    Ok(Json(json!({
        "me": me_view(&state, &u),
        "flags": flags,
        "limits": {
            "free_skips_per_day": state.cfg.free_skips_per_day,
            "skips_left": skips_left(&state, &u).await?,
            "skip_cooldown_secs": state.cfg.skip_cooldown_secs,
        },
        "online": state.presence.online(),
        "rules_version": state.cfg.rules_version,
        "moderation": { "extra_blocked_words": extra_words },
        "report_reasons": crate::routes::safety::REPORT_REASONS,
    })))
}

/// Public, no sign-in: what the welcome screen shows.
pub async fn public_status(State(state): State<AppState>) -> Json<Value> {
    Json(json!({
        "app": "Tapri",
        "online": state.presence.online(),
        "rules_version": state.cfg.rules_version,
        "min_age": 18,
    }))
}
