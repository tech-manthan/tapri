//! Matching: join the queue, wait, get a room, leave or skip.

use std::time::Duration;

use axum::extract::State;
use axum::http::StatusCode;
use axum::Json;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use uuid::Uuid;

use crate::auth::{flag_subject, ActiveUser, UserRow};
use crate::error::{AppError, AppJson, AppResult};
use crate::matching::{JoinOutcome, Ticket};
use crate::routes::me::load_user;
use crate::state::AppState;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Peer {
    pub id: Uuid,
    pub nickname: String,
    pub avatar: Option<String>,
    pub interests: Vec<String>,
    pub languages: Vec<String>,
    pub verified: bool,
    pub region: Option<String>,
    /// Their chat skin and profile theme from the store, if they picked one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub skin: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub theme: Option<String>,
    /// Karma of 90 or more. The app shows it only when karma is switched on.
    #[serde(default)]
    pub good_karma: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct MatchFound {
    pub status: String,
    pub room_id: String,
    pub mode: String,
    pub livekit_url: String,
    pub token: String,
    pub peer: Peer,
    pub shared_interests: Vec<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub icebreaker: Option<String>,
}

#[derive(Debug, Deserialize, Default)]
pub struct MatchFilters {
    #[serde(default)]
    pub shared_interest_only: bool,
    pub region: Option<String>,
    pub age_min: Option<i32>,
    pub age_max: Option<i32>,
    #[serde(default)]
    pub verified_only: bool,
}

#[derive(Debug, Deserialize)]
pub struct JoinRequest {
    #[serde(default = "text_mode")]
    pub mode: String,
    pub mood: Option<String>,
    #[serde(default)]
    pub filters: MatchFilters,
    /// Match only with people in this timed event.
    pub event: Option<Uuid>,
}

fn text_mode() -> String {
    "text".into()
}

fn today() -> chrono::NaiveDate {
    // Days roll over at midnight India time.
    (chrono::Utc::now() + chrono::Duration::minutes(330)).date_naive()
}

/// Skips left today, or None when unlimited (Plus).
pub async fn skips_left(state: &AppState, u: &UserRow) -> AppResult<Option<i32>> {
    if u.is_plus() {
        return Ok(None);
    }
    let row: Option<(i32, i32)> = sqlx::query_as("SELECT skips, rewarded_skips FROM daily_usage WHERE user_id = $1 AND day = $2")
        .bind(u.id)
        .bind(today())
        .fetch_optional(&state.db)
        .await?;
    let (used, bonus) = row.unwrap_or((0, 0));
    Ok(Some((state.cfg.free_skips_per_day + bonus - used).max(0)))
}

pub async fn add_usage(state: &AppState, user: Uuid, skips: i32, rewarded: i32) -> AppResult<()> {
    sqlx::query(
        "INSERT INTO daily_usage (user_id, day, skips, rewarded_skips) VALUES ($1, $2, $3, $4)
         ON CONFLICT (user_id, day) DO UPDATE SET skips = daily_usage.skips + $3, rewarded_skips = daily_usage.rewarded_skips + $4",
    )
    .bind(user)
    .bind(today())
    .bind(skips)
    .bind(rewarded)
    .execute(&state.db)
    .await?;
    Ok(())
}

async fn excluded_for(state: &AppState, user: Uuid) -> AppResult<std::collections::HashSet<Uuid>> {
    // A block covers every account on the blocked person's phones, so making a
    // new account on the same phone doesn't get them matched with you again.
    let rows: Vec<(Uuid,)> = sqlx::query_as(
        "WITH direct AS (SELECT blocked AS id FROM blocks WHERE blocker = $1 UNION SELECT blocker FROM blocks WHERE blocked = $1)
         SELECT id FROM direct
         UNION
         SELECT d2.user_id FROM devices d1 JOIN devices d2 ON d2.device_id = d1.device_id
          WHERE d1.user_id IN (SELECT id FROM direct)",
    )
    .bind(user)
    .fetch_all(&state.db)
    .await?;
    Ok(rows.into_iter().map(|r| r.0).collect())
}

pub const ICEBREAKERS: &[(&str, &str)] = &[
    ("cricket", "Kohli or Rohit, who's the better captain?"),
    ("cricket", "Test cricket or T20, which would you watch all day?"),
    ("music", "What song have you had on repeat this week?"),
    ("bollywood", "Which Bollywood movie can you watch again and again?"),
    ("movies", "Last movie that really surprised you?"),
    ("coding", "Tabs or spaces? Defend your answer."),
    ("travel", "One place in India everyone should visit once?"),
    ("food", "Best street food in your city?"),
    ("gaming", "Which game are you playing right now?"),
    ("books", "A book you'd recommend to anyone?"),
    ("fitness", "Morning workout or evening workout?"),
    ("anime", "Which anime would you show a beginner first?"),
];
pub const GENERAL_ICEBREAKERS: &[&str] = &[
    "Chai or coffee?",
    "What's the best thing that happened to you this week?",
    "If you could live in any city for a year, which one?",
    "Mountains or beaches?",
    "What's a skill you'd love to learn?",
];

pub fn pick_icebreaker(shared: &[String], seed: u128) -> String {
    let lowered: Vec<String> = shared.iter().map(|s| s.to_lowercase()).collect();
    let topical: Vec<&str> = ICEBREAKERS.iter().filter(|(t, _)| lowered.iter().any(|s| s == t)).map(|(_, q)| *q).collect();
    if !topical.is_empty() {
        topical[(seed % topical.len() as u128) as usize].to_string()
    } else {
        GENERAL_ICEBREAKERS[(seed % GENERAL_ICEBREAKERS.len() as u128) as usize].to_string()
    }
}

fn peer_of(u: &UserRow) -> Peer {
    Peer {
        id: u.id,
        nickname: u.nickname.clone().unwrap_or_else(|| "Someone".into()),
        avatar: u.avatar.clone(),
        interests: u.interests.clone(),
        languages: u.languages.clone(),
        verified: u.verified,
        region: u.region.clone(),
        skin: u.chat_skin.clone(),
        theme: u.profile_theme.clone(),
        good_karma: u.karma >= 90,
    }
}

fn shared(a: &[String], b: &[String]) -> Vec<String> {
    a.iter().filter(|x| b.iter().any(|y| y.eq_ignore_ascii_case(x))).cloned().collect()
}

/// Create the LiveKit room, log the match and build both sides' results.
pub(crate) async fn open_room(state: &AppState, me: &UserRow, other: &UserRow, mode: &str) -> AppResult<(MatchFound, MatchFound)> {
    let room = format!("m_{}", Uuid::new_v4().simple());
    if let Err(e) = state.rooms.create_room(&room, 2).await {
        tracing::warn!(error = %e, "create_room failed");
        // Production LiveKit runs with auto_create off, so the chat can't start.
        if state.cfg.is_prod() {
            return Err(AppError::new(StatusCode::SERVICE_UNAVAILABLE, "rtc_down", "Chat is busy right now. Try again in a minute."));
        }
    }
    sqlx::query("INSERT INTO match_log (room_id, user_a, user_b, mode) VALUES ($1, $2, $3, $4)")
        .bind(&room)
        .bind(me.id)
        .bind(other.id)
        .bind(mode)
        .execute(&state.db)
        .await?;
    let common = shared(&me.interests, &other.interests);
    let s = flag_subject(state, me).await?;
    let icebreaker = if state.flags.usable(&state.db, "icebreakers", &s).await? {
        Some(pick_icebreaker(&common, Uuid::new_v4().as_u128()))
    } else {
        None
    };
    let make = |viewer: &UserRow, peer: &UserRow| MatchFound {
        status: "matched".into(),
        room_id: room.clone(),
        mode: mode.into(),
        livekit_url: state.cfg.livekit_ws_url.clone(),
        token: state.minter.join_token(&room, &viewer.id.to_string(), viewer.nickname.as_deref().unwrap_or("Someone"), mode),
        peer: peer_of(peer),
        shared_interests: common.clone(),
        icebreaker: icebreaker.clone(),
    };
    Ok((make(me, other), make(other, me)))
}

pub async fn join(
    State(state): State<AppState>,
    ActiveUser(u): ActiveUser,
    AppJson(req): AppJson<JoinRequest>,
) -> AppResult<Json<Value>> {
    if u.status == "paused" {
        return Err(AppError::forbidden(
            "paused",
            "Your account is paused while our safety team checks a report. This usually takes under 24 hours.",
        ));
    }
    if let Some(secs) = state.cooldowns.remaining(u.id) {
        return Err(AppError::too_many("cooldown", "Take a breath. You can match again in a moment.", Some(secs)));
    }
    // Someone already matched with them while they weren't looking: hand that
    // chat over rather than leaving the other person waiting in it.
    if let Some(found) = state.mailbox.take(u.id) {
        return Ok(Json(serde_json::to_value(found).expect("json")));
    }
    // Starting a new match ends the live one, and that counts as leaving it.
    // Otherwise never pressing Skip would mean never using a skip.
    end_open(&state, u.id, "rejoined", true).await?;
    if !state.limiter.check(&format!("join:{}", u.id), 30, Duration::from_secs(60)) {
        return Err(AppError::too_many("slow_down", "You're matching very fast. Wait a minute.", Some(60)));
    }
    if let Some(0) = skips_left(&state, &u).await? {
        return Err(AppError::too_many(
            "out_of_skips",
            "You've used today's skips. Watch an ad for more, go Plus, or come back tomorrow.",
            None,
        ));
    }

    let subject = flag_subject(&state, &u).await?;
    let mode = req.mode.as_str();
    let media_flag = match mode {
        "text" => None,
        "voice" => Some(("voice_chat", "Voice chat")),
        "video" => Some(("video_chat", "Video chat")),
        _ => return Err(AppError::bad_request("bad_mode", "Unknown chat mode.")),
    };
    if let Some((key, label)) = media_flag {
        let view = state.flags.view(&state.db, key, &subject).await?;
        if !(view.on && !view.locked) {
            return Err(AppError::forbidden("feature_locked", format!("{label} isn't available for you yet.")));
        }
        // Free users get a few voice or video chats a day; Plus has no limit.
        if let Some(per_day) = view.config.get("free_per_day").and_then(|v| v.as_i64()).filter(|_| !u.is_plus()) {
            let used: (i64,) = sqlx::query_as(
                "SELECT count(*) FROM match_log WHERE mode = $2 AND (user_a = $1 OR user_b = $1)
                   AND started_at >= date_trunc('day', now() AT TIME ZONE 'Asia/Kolkata') AT TIME ZONE 'Asia/Kolkata'",
            )
            .bind(u.id)
            .bind(mode)
            .fetch_one(&state.db)
            .await?;
            if used.0 >= per_day {
                return Err(AppError::too_many(
                    "daily_limit",
                    format!("You've had today's free {} chats. Go Plus for more, or come back tomorrow.", mode),
                    None,
                ));
            }
        }
    }

    let interest_ok = state.flags.usable(&state.db, "interest_matching", &subject).await?;
    let filters_ok = state.flags.usable(&state.db, "region_age_filters", &subject).await?;
    let moods_ok = state.flags.usable(&state.db, "moods", &subject).await?;
    let f = &req.filters;
    let boosted: (bool,) = sqlx::query_as("SELECT boost_until IS NOT NULL AND boost_until > now() FROM users WHERE id = $1")
        .bind(u.id)
        .fetch_one(&state.db)
        .await?;

    let ticket = Ticket {
        user_id: u.id,
        mode: mode.into(),
        interests: u.interests.clone(),
        languages: u.languages.clone(),
        mood: if moods_ok { req.mood.clone().filter(|m| m.len() <= 40) } else { None },
        region: u.region.clone(),
        age: u.age(),
        require_shared_interest: interest_ok && f.shared_interest_only,
        want_region: if filters_ok { f.region.clone().filter(|r| !r.trim().is_empty()) } else { None },
        want_age: match (filters_ok, f.age_min, f.age_max) {
            (true, Some(lo), Some(hi)) if lo >= 18 && hi >= lo => Some((lo, hi)),
            _ => None,
        },
        want_verified: filters_ok && f.verified_only,
        verified: u.verified,
        boosted: boosted.0,
        excluded: excluded_for(&state, u.id).await?,
        event: match req.event {
            Some(id) if state.flags.usable(&state.db, "timed_events", &subject).await? => {
                if !crate::routes::extras::event_is_live(&state, id).await? {
                    return Err(AppError::bad_request("event_over", "That event has ended."));
                }
                Some(id)
            }
            _ => None,
        },
    };

    match state.matcher.join(ticket) {
        JoinOutcome::Waiting => Ok(Json(json!({ "status": "waiting", "online": state.presence.online() }))),
        JoinOutcome::Paired(peer_id) => {
            let peer = load_user(&state, peer_id).await?;
            let (mine, theirs) = open_room(&state, &u, &peer, mode).await?;
            state.mailbox.put(peer_id, theirs);
            Ok(Json(serde_json::to_value(mine).expect("json")))
        }
    }
}

pub async fn poll(State(state): State<AppState>, ActiveUser(u): ActiveUser) -> AppResult<Json<Value>> {
    if let Some(found) = state.mailbox.take(u.id) {
        return Ok(Json(serde_json::to_value(found).expect("json")));
    }
    match state.matcher.touch(u.id) {
        Some(waited) => {
            let s = flag_subject(&state, &u).await?;
            let buddy = state.flags.view(&state.db, "ai_buddy", &s).await?;
            let after = buddy.config.get("after_seconds").and_then(|v| v.as_u64()).unwrap_or(20);
            Ok(Json(json!({
                "status": "waiting",
                "waited_secs": waited.as_secs(),
                "online": state.presence.online(),
                "ai_buddy_offer": buddy.on && !buddy.locked && waited.as_secs() >= after,
            })))
        }
        None => Ok(Json(json!({ "status": "idle" }))),
    }
}

pub async fn cancel(State(state): State<AppState>, ActiveUser(u): ActiveUser) -> AppResult<Json<Value>> {
    state.matcher.cancel(u.id);
    // Matched a moment ago but cancelled before seeing it: close that chat so
    // the other person isn't left waiting in an empty room. Nobody pays.
    if let Some(found) = state.mailbox.take(u.id) {
        let how = Settled { ended_by: u.id, charged: None, reason: "cancelled".into() };
        finish(&state, &found.room_id, u.id, found.peer.id, how, false).await?;
    }
    Ok(Json(json!({ "status": "idle" })))
}

#[derive(Debug, Deserialize)]
pub struct LeaveRequest {
    pub room_id: String,
    /// skip | next | report | left | peer_left
    #[serde(default = "left")]
    pub reason: String,
}

fn left() -> String {
    "left".into()
}

/// A peer who hasn't shown up in the room this long after the match is treated
/// as gone. Below it nobody pays, since their phone may still be connecting.
pub const NO_SHOW_SECS: i64 = 20;
/// How long to wait for "they left" to come true before calling it disputed.
const PEER_LEFT_WAIT: Duration = Duration::from_millis(3000);
/// Disputed endings one person can be part of in a day (on either side) before
/// they start paying for them.
const MAX_DISPUTES_PER_DAY: i64 = 3;

/// Who ended a chat, who pays a skip for it, and the reason we log.
struct Settled {
    ended_by: Uuid,
    charged: Option<Uuid>,
    reason: String,
}

/// Decide who pays for ending a live chat. The app's own reason is only
/// believed where LiveKit, the reports table or the blocks table can back it.
/// `None` means the chat ended while we were checking.
async fn settle(state: &AppState, room: &str, me: Uuid, peer: Uuid, reason: &str, age_secs: i64) -> AppResult<Option<Settled>> {
    let s = |ended_by, charged, reason: &str| Some(Settled { ended_by, charged, reason: reason.into() });
    match reason {
        // Leaving right after reporting or blocking them is free, within limits.
        "report" if recently(state, "SELECT count(*) FROM reports WHERE reporter = $1 AND reported = $2 AND created_at > now() - interval '1 hour'", me, peer).await? => {
            Ok(s(me, None, "report"))
        }
        "block" if recently(state, "SELECT count(*) FROM blocks WHERE blocker = $1 AND blocked = $2 AND created_at > now() - interval '1 hour'", me, peer).await?
            && !recently_many(state, me).await? => Ok(s(me, None, "block")),
        // "They left first". The leaving phone says goodbye and hangs up, and its
        // own leave call usually lands a moment later, so give it time before
        // deciding. A goodbye packet can be faked by a phone that stays.
        "peer_left" | "disconnected" => {
            let deadline = tokio::time::Instant::now() + PEER_LEFT_WAIT;
            loop {
                if !still_open(state, room).await? {
                    return Ok(None);
                }
                match state.rooms.participants(room).await {
                    Ok(people) if !people.contains(&peer.to_string()) => {
                        // Gone. They pay, unless they never had time to arrive or
                        // we're both gone (a network drop on both sides).
                        let charged = (age_secs >= NO_SHOW_SECS && people.contains(&me.to_string())).then_some(peer);
                        return Ok(s(peer, charged, reason));
                    }
                    Ok(_) if tokio::time::Instant::now() < deadline => tokio::time::sleep(Duration::from_millis(300)).await,
                    Ok(_) => {
                        // Still there after the wait: either the caller is lying or
                        // the other phone sent a goodbye and stayed. We can't tell
                        // which, so nobody pays, until someone has been in too
                        // many of these today.
                        let disputes = |sql: &'static str, who: Uuid| async move {
                            sqlx::query_as::<_, (i64,)>(sql).bind(who).fetch_one(&state.db).await.map(|r| r.0)
                        };
                        let claimed = disputes(
                            "SELECT count(*) FROM match_log WHERE end_reason = 'peer_left_disputed' AND ended_by = $1 AND ended_at > now() - interval '24 hours'",
                            me,
                        )
                        .await?;
                        let stayed = disputes(
                            "SELECT count(*) FROM match_log WHERE end_reason = 'peer_left_disputed' AND (user_a = $1 OR user_b = $1)
                               AND ended_by <> $1 AND ended_at > now() - interval '24 hours'",
                            peer,
                        )
                        .await?;
                        let charged = if claimed >= MAX_DISPUTES_PER_DAY {
                            Some(me)
                        } else if stayed >= MAX_DISPUTES_PER_DAY {
                            Some(peer)
                        } else {
                            None
                        };
                        return Ok(s(me, charged, "peer_left_disputed"));
                    }
                    Err(e) => {
                        tracing::warn!(error = %e, "participants check failed");
                        return Ok(s(peer, None, reason));
                    }
                }
            }
        }
        // Skip, Next, Back or anything else: whoever ends a live chat first uses
        // a skip, unless the other person never turned up or already went.
        _ => match state.rooms.participants(room).await {
            Ok(people) if !people.contains(&peer.to_string()) => {
                Ok(s(me, (age_secs >= NO_SHOW_SECS).then_some(peer), reason))
            }
            Ok(_) => Ok(s(me, Some(me), reason)),
            Err(e) => {
                tracing::warn!(error = %e, "participants check failed");
                Ok(s(me, Some(me), reason))
            }
        },
    }
}

async fn still_open(state: &AppState, room: &str) -> AppResult<bool> {
    let r: Option<(bool,)> = sqlx::query_as("SELECT ended_at IS NULL FROM match_log WHERE room_id = $1")
        .bind(room)
        .fetch_optional(&state.db)
        .await?;
    Ok(r.map(|x| x.0).unwrap_or(false))
}

/// Close the chat once (only one caller can win), charge whoever pays, and
/// take the LiveKit room down. Returns whether this call ended it.
async fn finish(state: &AppState, room: &str, me: Uuid, peer: Uuid, how: Settled, cooldown: bool) -> AppResult<bool> {
    let done: Option<(i64,)> = sqlx::query_as(
        "UPDATE match_log SET ended_at = now(), ended_by = $2, end_reason = $3 WHERE room_id = $1 AND ended_at IS NULL
         RETURNING extract(epoch FROM now() - started_at)::bigint",
    )
    .bind(room)
    .bind(how.ended_by)
    .bind(&how.reason)
    .fetch_optional(&state.db)
    .await?;
    let Some((secs,)) = done else { return Ok(false) };
    if !matches!(how.reason.as_str(), "report" | "block" | "paused" | "banned") {
        crate::routes::extras::karma_for_chat(state, me, peer, secs).await?;
    }
    if let Some(who) = how.charged {
        let payer = load_user(state, who).await?;
        if !payer.is_plus() {
            add_usage(state, who, 1, 0).await?;
        }
        if cooldown {
            state.cooldowns.start(who, Duration::from_secs(state.cfg.skip_cooldown_secs));
        }
    }
    state.matcher.remember_pair(me, peer);
    let rooms = state.rooms.clone();
    let room = room.to_string();
    tokio::spawn(async move {
        if let Err(e) = rooms.delete_room(&room).await {
            tracing::warn!(error = %e, "delete_room failed");
        }
    });
    Ok(true)
}

/// End every live chat this user is in. With `charge`, as if they had left it
/// (used when they start a new match without leaving the old one); without, no
/// one pays (bans, pauses, account deletion).
pub async fn end_open_chats(state: &AppState, user: Uuid, reason: &str) -> AppResult<()> {
    end_open(state, user, reason, false).await
}

async fn end_open(state: &AppState, user: Uuid, reason: &str, charge: bool) -> AppResult<()> {
    let open: Vec<(String, Uuid, Uuid, i64)> = sqlx::query_as(
        "SELECT room_id, user_a, user_b, extract(epoch FROM now() - started_at)::bigint FROM match_log
          WHERE (user_a = $1 OR user_b = $1) AND ended_at IS NULL",
    )
    .bind(user)
    .fetch_all(&state.db)
    .await?;
    for (room, a, b, age) in open {
        let peer = if a == user { b } else { a };
        let how = if charge {
            match settle(state, &room, user, peer, reason, age).await? {
                Some(h) => h,
                None => continue,
            }
        } else {
            Settled { ended_by: user, charged: None, reason: reason.into() }
        };
        finish(state, &room, user, peer, how, false).await?;
    }
    Ok(())
}

/// End a chat. Whoever ends it first uses one of today's skips (see `settle`).
pub async fn leave(
    State(state): State<AppState>,
    ActiveUser(u): ActiveUser,
    AppJson(req): AppJson<LeaveRequest>,
) -> AppResult<Json<Value>> {
    let row: Option<(Uuid, Uuid, Option<chrono::DateTime<chrono::Utc>>, i64)> = sqlx::query_as(
        "SELECT user_a, user_b, ended_at, extract(epoch FROM now() - started_at)::bigint FROM match_log WHERE room_id = $1",
    )
    .bind(&req.room_id)
    .fetch_optional(&state.db)
    .await?;
    let Some((a, b, ended, age)) = row else { return Err(AppError::not_found("No such chat.")) };
    if u.id != a && u.id != b {
        return Err(AppError::not_found("No such chat."));
    }
    let peer = if u.id == a { b } else { a };
    if ended.is_none() {
        if let Some(how) = settle(&state, &req.room_id, u.id, peer, &req.reason, age).await? {
            finish(&state, &req.room_id, u.id, peer, how, true).await?;
        }
    }
    let me = load_user(&state, u.id).await?;
    Ok(Json(json!({ "ended": true, "skips_left": skips_left(&state, &me).await? })))
}

async fn recently(state: &AppState, sql: &str, me: Uuid, other: Uuid) -> AppResult<bool> {
    let n: (i64,) = sqlx::query_as(sql).bind(me).bind(other).fetch_one(&state.db).await?;
    Ok(n.0 > 0)
}

/// Blocking ten people in a day stops being a free way out of chats.
async fn recently_many(state: &AppState, me: Uuid) -> AppResult<bool> {
    let n: (i64,) = sqlx::query_as("SELECT count(*) FROM blocks WHERE blocker = $1 AND created_at > now() - interval '24 hours'")
        .bind(me)
        .fetch_one(&state.db)
        .await?;
    Ok(n.0 > 10)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn icebreakers_follow_shared_interests() {
        let q = pick_icebreaker(&["Cricket".into()], 0);
        assert!(q.contains("captain") || q.contains("cricket"));
        let g = pick_icebreaker(&[], 1);
        assert!(GENERAL_ICEBREAKERS.contains(&g.as_str()));
    }
}
