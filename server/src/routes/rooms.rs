//! Group rooms (5 to 10 people, text), voice rooms (a host and speakers,
//! everyone else listens) and creator rooms (voice rooms where listeners can
//! tip the host in coins).
//!
//! Who is in which room lives in memory, with a copy of joins and leaves in
//! `room_members` for safety reviews. What anyone says goes phone to phone
//! over LiveKit and is never seen here.

use std::collections::{HashMap, HashSet};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use axum::extract::{Path, Query, State};
use axum::http::StatusCode;
use axum::Json;
use serde::Deserialize;
use serde_json::{json, Value};
use uuid::Uuid;

use crate::auth::{ActiveUser, UserRow};
use crate::error::{AppError, AppJson, AppResult};
use crate::routes::extras::require;
use crate::routes::growth::cfg_int;
use crate::state::AppState;

/// Topics a room can have. Rooms have no free-text names, so nobody can put
/// a phone number or an insult in a room list.
pub const TOPICS: &[&str] = &[
    "Cricket", "Bollywood", "Music", "Movies", "Coding", "Gaming", "Books", "Travel", "Food", "Fitness", "Anime", "Startups",
    "Study together", "Just chatting", "Language practice", "Memes",
];
pub const LANGUAGES: &[&str] = &["English", "Hindi", "Hinglish", "Tamil", "Telugu", "Bengali", "Marathi", "Kannada", "Malayalam", "Gujarati", "Punjabi"];

/// Someone not seen for this long has gone.
const SEEN_TIMEOUT: Duration = Duration::from_secs(60);
const MAX_ROOMS: usize = 5_000;

struct Member {
    last_seen: Instant,
    speaker: bool,
    nickname: String,
    avatar: Option<String>,
}

struct Room {
    kind: String,
    host: Uuid,
    topic: String,
    language: String,
    max: usize,
    members: HashMap<Uuid, Member>,
    removed: HashSet<Uuid>,
    hands: HashSet<Uuid>,
}

#[derive(Default)]
pub struct RoomHub {
    rooms: Mutex<HashMap<String, Room>>,
}

impl RoomHub {
    /// Members not seen lately leave; rooms left empty or without their host close.
    fn sweep(&self) -> Vec<String> {
        let mut closed = vec![];
        let mut map = self.rooms.lock().unwrap();
        for (id, r) in map.iter_mut() {
            r.members.retain(|_, m| m.last_seen.elapsed() < SEEN_TIMEOUT);
            if !r.members.contains_key(&r.host) {
                closed.push(id.clone());
            }
        }
        for id in &closed {
            map.remove(id);
        }
        closed
    }

    /// Every room this person is in, for when they're paused or banned.
    pub fn remove_everywhere(&self, user: Uuid) -> Vec<(String, bool)> {
        let mut out = vec![];
        let mut map = self.rooms.lock().unwrap();
        for (id, r) in map.iter_mut() {
            if r.members.remove(&user).is_some() {
                out.push((id.clone(), r.host == user));
            }
        }
        for (id, host) in &out {
            if *host {
                map.remove(id);
            }
        }
        out
    }
}

fn flag_for(kind: &str) -> AppResult<&'static str> {
    Ok(match kind {
        "group" => "group_rooms",
        "voice" => "voice_rooms",
        "creator" => "creator_rooms",
        _ => return Err(AppError::bad_request("bad_kind", "Unknown kind of room.")),
    })
}

fn not_paused(u: &UserRow) -> AppResult<()> {
    if u.status == "paused" {
        return Err(AppError::forbidden("paused", "Your account is paused while our safety team checks a report."));
    }
    Ok(())
}

async fn close_room(state: &AppState, id: &str) {
    let _ = sqlx::query("UPDATE room_log SET ended_at = now() WHERE room_id = $1 AND ended_at IS NULL").bind(id).execute(&state.db).await;
    let _ = sqlx::query("UPDATE room_members SET left_at = now() WHERE room_id = $1 AND left_at IS NULL").bind(id).execute(&state.db).await;
    let rooms = state.rooms.clone();
    let id = id.to_string();
    tokio::spawn(async move {
        let _ = rooms.delete_room(&id).await;
    });
}

async fn sweep(state: &AppState) {
    for id in state.room_hub.sweep() {
        close_room(state, &id).await;
    }
}

/// A LiveKit token stays valid for a few minutes, so someone removed from a
/// room (or who left, or was banned) could rejoin with it. Every few seconds
/// we compare who LiveKit has in each room with our member list and take out
/// anyone who isn't on it.
pub async fn enforce_members(state: &AppState) {
    sweep(state).await;
    let rooms: Vec<(String, Vec<String>)> = {
        let map = state.room_hub.rooms.lock().unwrap();
        map.iter().map(|(id, r)| (id.clone(), r.members.keys().map(|k| k.to_string()).collect())).collect()
    };
    for (id, members) in rooms {
        let Ok(present) = state.rooms.participants(&id).await else { continue };
        for who in present.into_iter().filter(|p| !members.contains(p)) {
            tracing::info!(room = %id, "removing someone who isn't a member");
            let _ = state.rooms.remove_participant(&id, &who).await;
        }
    }
}

pub fn spawn_room_guard(state: AppState) {
    tokio::spawn(async move {
        let mut tick = tokio::time::interval(Duration::from_secs(10));
        loop {
            tick.tick().await;
            enforce_members(&state).await;
        }
    });
}

#[derive(Deserialize)]
pub struct ListQuery {
    pub kind: String,
}

pub async fn list_rooms(State(state): State<AppState>, ActiveUser(u): ActiveUser, Query(q): Query<ListQuery>) -> AppResult<Json<Value>> {
    require(&state, &u, flag_for(&q.kind)?).await?;
    sweep(&state).await;
    let map = state.room_hub.rooms.lock().unwrap();
    let mut rooms: Vec<Value> = map
        .iter()
        .filter(|(_, r)| r.kind == q.kind && !r.removed.contains(&u.id))
        .map(|(id, r)| {
            json!({
                "room_id": id, "topic": r.topic, "language": r.language, "people": r.members.len(), "max": r.max,
                "host": r.members.get(&r.host).map(|m| m.nickname.clone()),
                "full": r.members.len() >= r.max,
            })
        })
        .collect();
    rooms.sort_by_key(|r| std::cmp::Reverse(r["people"].as_u64().unwrap_or(0)));
    rooms.truncate(50);
    Ok(Json(json!({ "rooms": rooms, "topics": TOPICS, "languages": LANGUAGES })))
}

#[derive(Deserialize)]
pub struct CreateRoom {
    pub kind: String,
    pub topic: String,
    #[serde(default = "english")]
    pub language: String,
}

fn english() -> String {
    "English".into()
}

pub async fn create_room(State(state): State<AppState>, ActiveUser(u): ActiveUser, AppJson(req): AppJson<CreateRoom>) -> AppResult<Json<Value>> {
    not_paused(&u)?;
    let cfg = require(&state, &u, flag_for(&req.kind)?).await?;
    if !TOPICS.contains(&req.topic.as_str()) || !LANGUAGES.contains(&req.language.as_str()) {
        return Err(AppError::bad_request("bad_topic", "Pick a topic and language from the list."));
    }
    if !state.limiter.check(&format!("room_create:{}", u.id), 10, Duration::from_secs(3600)) {
        return Err(AppError::too_many("slow_down", "You've opened a lot of rooms. Try again later.", Some(600)));
    }
    sweep(&state).await;
    let max = match req.kind.as_str() {
        "group" => cfg_int(&cfg, "max_size", 10, 5, 10),
        "voice" => cfg_int(&cfg, "max_size", 50, 5, 200),
        _ => cfg_int(&cfg, "max_size", 200, 5, 1000),
    } as usize;
    let id = format!("r_{}", Uuid::new_v4().simple());
    {
        let map = state.room_hub.rooms.lock().unwrap();
        if map.len() >= MAX_ROOMS {
            return Err(AppError::too_many("busy", "Rooms are busy right now.", Some(60)));
        }
        if map.values().any(|r| r.host == u.id) {
            return Err(AppError::bad_request("already_hosting", "You're already hosting a room."));
        }
    }
    if let Err(e) = state.rooms.create_room(&id, max as u32).await {
        tracing::warn!(error = %e, "create_room failed");
        if state.cfg.is_prod() {
            return Err(AppError::new(StatusCode::SERVICE_UNAVAILABLE, "rtc_down", "Rooms are busy right now. Try again in a minute."));
        }
    }
    sqlx::query("INSERT INTO room_log (room_id, kind, host, topic) VALUES ($1, $2, $3, $4)")
        .bind(&id)
        .bind(&req.kind)
        .bind(u.id)
        .bind(&req.topic)
        .execute(&state.db)
        .await?;
    state.room_hub.rooms.lock().unwrap().insert(
        id.clone(),
        Room {
            kind: req.kind.clone(),
            host: u.id,
            topic: req.topic.clone(),
            language: req.language.clone(),
            max,
            members: HashMap::new(),
            removed: HashSet::new(),
            hands: HashSet::new(),
        },
    );
    join_inner(&state, &u, &id).await
}

pub async fn join_room(State(state): State<AppState>, ActiveUser(u): ActiveUser, Path(id): Path<String>) -> AppResult<Json<Value>> {
    not_paused(&u)?;
    let kind = state.room_hub.rooms.lock().unwrap().get(&id).map(|r| r.kind.clone()).ok_or_else(|| AppError::not_found("That room has closed."))?;
    require(&state, &u, flag_for(&kind)?).await?;
    if !state.limiter.check(&format!("room_join:{}", u.id), 30, Duration::from_secs(60)) {
        return Err(AppError::too_many("slow_down", "Slow down a little.", Some(60)));
    }
    join_inner(&state, &u, &id).await
}

async fn join_inner(state: &AppState, u: &UserRow, id: &str) -> AppResult<Json<Value>> {
    // Nobody you've blocked, or who blocked you, can be in the same room.
    let members: Vec<Uuid> = state.room_hub.rooms.lock().unwrap().get(id).map(|r| r.members.keys().copied().collect()).unwrap_or_default();
    let blocked: (i64,) = sqlx::query_as("SELECT count(*) FROM blocks WHERE (blocker = $1 AND blocked = ANY($2)) OR (blocked = $1 AND blocker = ANY($2))")
        .bind(u.id)
        .bind(&members)
        .fetch_one(&state.db)
        .await?;
    if blocked.0 > 0 {
        return Err(AppError::forbidden("blocked", "You can't join this room."));
    }
    let (kind, host, topic, speaker) = {
        let mut map = state.room_hub.rooms.lock().unwrap();
        let r = map.get_mut(id).ok_or_else(|| AppError::not_found("That room has closed."))?;
        if r.removed.contains(&u.id) {
            return Err(AppError::forbidden("removed", "The host removed you from this room."));
        }
        if !r.members.contains_key(&u.id) && r.members.len() >= r.max {
            return Err(AppError::too_many("room_full", "That room is full.", None));
        }
        let speaker = r.host == u.id || r.members.get(&u.id).map(|m| m.speaker).unwrap_or(false);
        r.members.insert(
            u.id,
            Member { last_seen: Instant::now(), speaker, nickname: u.nickname.clone().unwrap_or_else(|| "Someone".into()), avatar: u.avatar.clone() },
        );
        (r.kind.clone(), r.host, r.topic.clone(), speaker)
    };
    sqlx::query("INSERT INTO room_members (room_id, user_id) VALUES ($1, $2)").bind(id).bind(u.id).execute(&state.db).await?;
    // Group rooms are text only; voice and creator rooms let speakers talk.
    let speak = kind != "group" && speaker;
    let token = state.minter.room_token(id, &u.id.to_string(), u.nickname.as_deref().unwrap_or("Someone"), speak);
    Ok(Json(json!({
        "room_id": id, "kind": kind, "topic": topic, "host": host, "role": if host == u.id { "host" } else if speak { "speaker" } else { "listener" },
        "livekit_url": state.cfg.livekit_ws_url, "token": token,
    })))
}

/// Who's in the room. The app calls this every few seconds, which also
/// tells us the caller is still there.
pub async fn room_detail(State(state): State<AppState>, ActiveUser(u): ActiveUser, Path(id): Path<String>) -> AppResult<Json<Value>> {
    let mut map = state.room_hub.rooms.lock().unwrap();
    let r = map.get_mut(&id).ok_or_else(|| AppError::not_found("That room has closed."))?;
    let Some(me) = r.members.get_mut(&u.id) else { return Err(AppError::not_found("You're not in this room.")) };
    me.last_seen = Instant::now();
    let host = r.host;
    Ok(Json(json!({
        "room_id": id, "kind": r.kind, "topic": r.topic, "host": host,
        "members": r.members.iter().map(|(id, m)| json!({
            "id": id, "nickname": m.nickname, "avatar": m.avatar, "speaker": m.speaker || *id == host,
            "hand": r.hands.contains(id),
        })).collect::<Vec<_>>(),
    })))
}

pub async fn leave_room(State(state): State<AppState>, ActiveUser(u): ActiveUser, Path(id): Path<String>) -> AppResult<Json<Value>> {
    let close = {
        let mut map = state.room_hub.rooms.lock().unwrap();
        let Some(r) = map.get_mut(&id) else { return Ok(Json(json!({ "left": true }))) };
        r.members.remove(&u.id);
        r.hands.remove(&u.id);
        let close = r.host == u.id;
        if close {
            map.remove(&id);
        }
        close
    };
    sqlx::query("UPDATE room_members SET left_at = now() WHERE room_id = $1 AND user_id = $2 AND left_at IS NULL")
        .bind(&id)
        .bind(u.id)
        .execute(&state.db)
        .await?;
    if close {
        close_room(&state, &id).await;
    }
    Ok(Json(json!({ "left": true, "closed": close })))
}

#[derive(Deserialize)]
pub struct Target {
    pub user_id: Uuid,
    #[serde(default)]
    pub speak: bool,
}

fn host_of(state: &AppState, id: &str, u: Uuid) -> AppResult<String> {
    let map = state.room_hub.rooms.lock().unwrap();
    let r = map.get(id).ok_or_else(|| AppError::not_found("That room has closed."))?;
    if r.host != u {
        return Err(AppError::forbidden("not_host", "Only the host can do that."));
    }
    Ok(r.kind.clone())
}

/// The host removes someone. They can't come back to this room.
pub async fn remove_member(State(state): State<AppState>, ActiveUser(u): ActiveUser, Path(id): Path<String>, AppJson(t): AppJson<Target>) -> AppResult<Json<Value>> {
    host_of(&state, &id, u.id)?;
    if t.user_id == u.id {
        return Err(AppError::bad_request("self", "You can't remove yourself."));
    }
    {
        let mut map = state.room_hub.rooms.lock().unwrap();
        if let Some(r) = map.get_mut(&id) {
            r.members.remove(&t.user_id);
            r.hands.remove(&t.user_id);
            r.removed.insert(t.user_id);
        }
    }
    sqlx::query("UPDATE room_members SET left_at = now() WHERE room_id = $1 AND user_id = $2 AND left_at IS NULL")
        .bind(&id)
        .bind(t.user_id)
        .execute(&state.db)
        .await?;
    let _ = state.rooms.remove_participant(&id, &t.user_id.to_string()).await;
    Ok(Json(json!({ "removed": true })))
}

/// A listener asks to speak.
pub async fn raise_hand(State(state): State<AppState>, ActiveUser(u): ActiveUser, Path(id): Path<String>) -> AppResult<Json<Value>> {
    let mut map = state.room_hub.rooms.lock().unwrap();
    let r = map.get_mut(&id).ok_or_else(|| AppError::not_found("That room has closed."))?;
    if r.kind == "group" || !r.members.contains_key(&u.id) {
        return Err(AppError::bad_request("no_hands", "Not in a voice room."));
    }
    r.hands.insert(u.id);
    Ok(Json(json!({ "hand": true })))
}

/// The host lets someone speak, or stops them.
pub async fn set_speaker(State(state): State<AppState>, ActiveUser(u): ActiveUser, Path(id): Path<String>, AppJson(t): AppJson<Target>) -> AppResult<Json<Value>> {
    let kind = host_of(&state, &id, u.id)?;
    if kind == "group" {
        return Err(AppError::bad_request("no_voice", "Group rooms are text only."));
    }
    let cfg = require(&state, &u, flag_for(&kind)?).await?;
    let max_speakers = cfg_int(&cfg, "max_speakers", 8, 1, 50) as usize;
    {
        let mut map = state.room_hub.rooms.lock().unwrap();
        let r = map.get_mut(&id).ok_or_else(|| AppError::not_found("That room has closed."))?;
        let speakers = r.members.values().filter(|m| m.speaker).count();
        let Some(m) = r.members.get_mut(&t.user_id) else { return Err(AppError::not_found("They've left.")) };
        if t.speak && !m.speaker && speakers >= max_speakers {
            return Err(AppError::bad_request("too_many_speakers", "That's the most speakers a room can have."));
        }
        m.speaker = t.speak;
        r.hands.remove(&t.user_id);
    }
    // A speaker who's under review or below the karma bar can't be given a mic.
    if t.speak {
        let target = crate::routes::me::load_user(&state, t.user_id).await?;
        if require(&state, &target, flag_for(&kind)?).await.is_err() || target.status != "active" {
            let mut map = state.room_hub.rooms.lock().unwrap();
            if let Some(m) = map.get_mut(&id).and_then(|r| r.members.get_mut(&t.user_id)) {
                m.speaker = false;
            }
            return Err(AppError::forbidden("feature_locked", "They can't speak in rooms yet."));
        }
    }
    state.rooms.set_speaker(&id, &t.user_id.to_string(), t.speak).await.map_err(|e| {
        tracing::warn!(error = %e, "set_speaker failed");
        AppError::new(StatusCode::SERVICE_UNAVAILABLE, "rtc_down", "Couldn't change that right now.")
    })?;
    Ok(Json(json!({ "speaker": t.speak })))
}

#[derive(Deserialize)]
pub struct TipRequest {
    pub coins: i32,
}

/// Tip the host of a creator room. The tipper pays the full amount; the host
/// earns it less the platform's cut, as earnings that can't be spent or
/// cashed out until payouts are set up.
pub async fn tip(State(state): State<AppState>, ActiveUser(u): ActiveUser, Path(id): Path<String>, AppJson(req): AppJson<TipRequest>) -> AppResult<Json<Value>> {
    not_paused(&u)?;
    let host = {
        let map = state.room_hub.rooms.lock().unwrap();
        let r = map.get(&id).ok_or_else(|| AppError::not_found("That room has closed."))?;
        if r.kind != "creator" {
            return Err(AppError::bad_request("no_tips", "Tips are only for creator rooms."));
        }
        if !r.members.contains_key(&u.id) {
            return Err(AppError::not_found("You're not in this room."));
        }
        r.host
    };
    if host == u.id {
        return Err(AppError::bad_request("self_tip", "You can't tip yourself."));
    }
    let cfg = require(&state, &u, "creator_rooms").await?;
    let min = cfg_int(&cfg, "min_tip", 5, 1, 10_000);
    let max = cfg_int(&cfg, "max_tip", 500, min, 100_000);
    let cut = cfg_int(&cfg, "platform_cut_percent", 30, 0, 100);
    if req.coins < min || req.coins > max {
        return Err(AppError::bad_request("bad_tip", format!("Tips are {min} to {max} coins.")));
    }
    if !state.limiter.check(&format!("tip:{}", u.id), 20, Duration::from_secs(60)) {
        return Err(AppError::too_many("slow_down", "Slow down a little.", Some(60)));
    }
    let creator_coins = (i64::from(req.coins) * i64::from(100 - cut) / 100) as i32;
    let mut tx = state.db.begin().await?;
    // Only bought coins can be tipped, so coins farmed from games or streaks
    // never turn into creator earnings.
    let row: Option<(i32,)> = sqlx::query_as(
        "UPDATE users SET coins = coins - $2, tippable_coins = tippable_coins - $2
          WHERE id = $1 AND coins >= $2 AND tippable_coins >= $2 RETURNING coins",
    )
    .bind(u.id)
    .bind(req.coins)
    .fetch_optional(&mut *tx)
    .await?;
    let Some((balance,)) = row else {
        return Err(AppError::bad_request("not_enough_coins", "Tips use coins you bought, and you don't have enough of those."));
    };
    sqlx::query("UPDATE users SET creator_earnings = creator_earnings + $2 WHERE id = $1").bind(host).bind(creator_coins).execute(&mut *tx).await?;
    sqlx::query("INSERT INTO tips (id, room_id, from_user, to_user, coins, creator_coins) VALUES ($1, $2, $3, $4, $5, $6)")
        .bind(Uuid::new_v4())
        .bind(&id)
        .bind(u.id)
        .bind(host)
        .bind(req.coins)
        .bind(creator_coins)
        .execute(&mut *tx)
        .await?;
    sqlx::query("INSERT INTO coin_ledger (id, user_id, delta, reason, ref) VALUES ($1, $2, $3, 'tip', $4)")
        .bind(Uuid::new_v4())
        .bind(u.id)
        .bind(-req.coins)
        .bind(&id)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    // Everyone in the room sees the tip, from the server, so nobody can fake one.
    let notice = json!({ "t": "tip", "from": u.nickname.as_deref().unwrap_or("Someone"), "coins": req.coins });
    let _ = state.rooms.send_data(&id, notice.to_string().as_bytes(), "srv", &[]).await;
    Ok(Json(json!({ "tipped": req.coins, "coins": balance })))
}

/// Were these two people in the same room in the last 90 days? Reports from
/// rooms need it.
pub async fn shared_room(state: &AppState, a: Uuid, b: Uuid, room: Option<&str>) -> AppResult<bool> {
    let n: (i64,) = sqlx::query_as(
        "SELECT count(*) FROM room_members x JOIN room_members y ON x.room_id = y.room_id
          WHERE x.user_id = $1 AND y.user_id = $2 AND x.joined_at > now() - interval '90 days'
            AND ($3::text IS NULL OR x.room_id = $3)",
    )
    .bind(a)
    .bind(b)
    .bind(room)
    .fetch_one(&state.db)
    .await?;
    Ok(n.0 > 0)
}
