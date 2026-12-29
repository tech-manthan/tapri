pub mod admin;
pub mod app_config;
pub mod auth;
pub mod extras;
pub mod games;
pub mod growth;
pub mod matching;
pub mod me;
pub mod pages;
pub mod rooms;
pub mod safety;

use axum::routing::{delete, get, patch, post, put};
use axum::Router;

use crate::state::AppState;

pub fn router() -> Router<AppState> {
    let api = Router::new()
        .route("/status", get(app_config::public_status))
        .route("/auth/otp", post(auth::request_otp))
        .route("/auth/verify", post(auth::verify_otp))
        .route("/config", get(app_config::get_config))
        .route("/me", get(me::get_me).delete(me::delete_me))
        .route("/me/profile", put(me::put_profile))
        .route("/me/logout", post(me::logout))
        .route("/match/join", post(matching::join))
        .route("/match/poll", get(matching::poll))
        .route("/match/cancel", post(matching::cancel))
        .route("/match/leave", post(matching::leave))
        .route("/reports", post(safety::create_report))
        .route("/blocks", get(safety::list_blocks).post(safety::create_block))
        .route("/blocks/{id}", delete(safety::delete_block))
        .route("/grievances", post(safety::create_grievance))
        .route("/rewards/skips", post(growth::claim_rewarded_skips))
        .route("/rewards/streak", post(growth::claim_streak))
        .route("/rewards/admob-ssv", get(growth::admob_ssv))
        .route("/buddy/reply", post(growth::buddy_reply))
        .route("/purchases/verify", post(growth::verify_purchase))
        .route("/gifts", get(growth::list_gifts).post(growth::send_gift))
        .route("/boost", post(growth::buy_boost))
        .route("/games", post(games::start_game))
        .route("/games/{gid}/result", post(games::game_result))
        .route("/icebreakers", get(extras::list_icebreakers))
        .route("/store", get(extras::store))
        .route("/store/buy", post(extras::buy_item))
        .route("/store/active", put(extras::set_active))
        .route("/events", get(extras::list_events))
        .route("/reconnect", get(extras::list_reconnect).post(extras::request_reconnect))
        .route("/verify", get(extras::verify_status).post(extras::verify_start))
        .route("/verify/{id}/photo", post(extras::verify_photo))
        .route("/photos", post(extras::photo_ticket))
        .route("/rooms", get(rooms::list_rooms).post(rooms::create_room))
        .route("/rooms/{id}", get(rooms::room_detail))
        .route("/rooms/{id}/join", post(rooms::join_room))
        .route("/rooms/{id}/leave", post(rooms::leave_room))
        .route("/rooms/{id}/remove", post(rooms::remove_member))
        .route("/rooms/{id}/hand", post(rooms::raise_hand))
        .route("/rooms/{id}/speakers", post(rooms::set_speaker))
        .route("/rooms/{id}/tips", post(rooms::tip))
        .route("/friends", get(growth::list_friends).post(growth::request_friend))
        .route("/friends/{id}", delete(growth::remove_friend))
        .route("/friends/{id}/chat", post(growth::chat_with_friend))
        .route("/admin/flags", get(admin::list_flags))
        .route("/admin/flags/{key}", patch(admin::update_flag))
        .route("/admin/reports", get(admin::list_reports))
        .route("/admin/reports/{id}/resolve", post(admin::resolve_report))
        .route("/admin/bans", get(admin::list_bans))
        .route("/admin/users/{id}/unban", post(admin::unban_user))
        .route("/admin/grievances", get(admin::list_grievances))
        .route("/admin/grievances/{id}", patch(admin::update_grievance))
        .route("/admin/stats", get(admin::stats))
        .route("/admin/events", get(extras::admin_list_events).post(extras::admin_create_event))
        .route("/admin/events/{id}", delete(extras::admin_delete_event))
        .route("/admin/verifications", get(extras::admin_list_verifications))
        .route("/admin/verifications/{id}", post(extras::admin_decide_verification))
        .route("/admin/verifications/{id}/photo", get(extras::admin_verification_photo));

    Router::new()
        .nest("/v1", api)
        .route("/account/delete", get(pages::delete_page).post(pages::delete_submit))
        .route("/grievance", get(pages::grievance_page).post(pages::grievance_submit))
        .route("/rules", get(pages::rules_page))
        .route("/privacy", get(pages::privacy_page))
        .route("/terms", get(pages::terms_page))
        .route("/healthz", get(|| async { "ok" }))
}
