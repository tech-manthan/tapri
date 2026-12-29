//! Coins for games. Games are played phone to phone; this only hears that a
//! coin game started, and at the end both phones' lists of moves. Coins are
//! paid when the two lists match, the server's own copy of the rules replays
//! them to a win, and none of the anti-farming limits stop it.

use std::collections::HashMap;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use axum::extract::{Path, State};
use axum::Json;
use serde::Deserialize;
use serde_json::{json, Value};
use uuid::Uuid;

use crate::auth::{flag_subject, ActiveUser, UserRow};
use crate::error::{AppError, AppJson, AppResult};
use crate::games::{self, Outcome};
use crate::routes::growth::cfg_int;
use crate::state::AppState;

/// A coin game the server has heard about. Lives in memory only; the moves
/// are dropped as soon as the game is checked.
struct RatedGame {
    room_id: String,
    game: String,
    players: [Uuid; 2],
    started: Instant,
    reports: HashMap<Uuid, (usize, Vec<(usize, Value)>)>,
    settled: bool,
}

#[derive(Default)]
pub struct GameReports {
    games: Mutex<HashMap<String, RatedGame>>,
}

const MAX_GAMES: usize = 50_000;
const KEEP_FOR: Duration = Duration::from_secs(3 * 3600);

impl GameReports {
    fn sweep(map: &mut HashMap<String, RatedGame>) {
        if map.len() > MAX_GAMES / 2 {
            map.retain(|_, g| g.started.elapsed() < KEEP_FOR && !g.settled);
        }
    }
}

fn gid_ok(g: &str) -> bool {
    (16..=32).contains(&g.len()) && g.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

async fn require_games(state: &AppState, u: &UserRow, game: &str) -> AppResult<Value> {
    let s = flag_subject(state, u).await?;
    for key in ["icebreakers", &format!("game_{game}")] {
        if !state.flags.usable(&state.db, key, &s).await? {
            return Err(AppError::forbidden("feature_off", "That game isn't available."));
        }
    }
    let rewards = state.flags.view(&state.db, "game_rewards", &s).await?;
    if !(rewards.on && !rewards.locked) {
        return Err(AppError::forbidden("feature_off", "Games don't earn coins right now."));
    }
    Ok(rewards.config)
}

#[derive(Deserialize)]
pub struct StartRequest {
    pub room_id: String,
    pub gid: String,
    pub game: String,
}

pub async fn start_game(State(state): State<AppState>, ActiveUser(u): ActiveUser, AppJson(req): AppJson<StartRequest>) -> AppResult<Json<Value>> {
    if !games::RATED.contains(&req.game.as_str()) || !gid_ok(&req.gid) {
        return Err(AppError::bad_request("bad_game", "Not a coin game."));
    }
    require_games(&state, &u, &req.game).await?;
    if !state.limiter.check(&format!("gamestart:{}", u.id), 60, Duration::from_secs(3600)) {
        return Err(AppError::too_many("slow_down", "That's a lot of games. Take a break.", Some(600)));
    }
    // Only in a live one-to-one chat the caller is in. Friend chats and
    // rooms don't earn coins.
    let pair: Option<(Uuid, Uuid)> = sqlx::query_as("SELECT user_a, user_b FROM match_log WHERE room_id = $1 AND ended_at IS NULL")
        .bind(&req.room_id)
        .fetch_optional(&state.db)
        .await?;
    let Some((a, b)) = pair.filter(|(a, b)| *a == u.id || *b == u.id) else {
        return Err(AppError::not_found("That chat has ended."));
    };
    let mut map = state.games.games.lock().unwrap();
    GameReports::sweep(&mut map);
    if map.len() >= MAX_GAMES {
        return Err(AppError::too_many("busy", "Games are busy right now.", Some(60)));
    }
    match map.get(&req.gid) {
        Some(g) if g.room_id != req.room_id || g.game != req.game => return Err(AppError::bad_request("bad_game", "That game id is taken.")),
        Some(_) => {}
        None => {
            map.insert(
                req.gid.clone(),
                RatedGame { room_id: req.room_id, game: req.game, players: [a, b], started: Instant::now(), reports: HashMap::new(), settled: false },
            );
        }
    }
    Ok(Json(json!({ "ok": true })))
}

#[derive(Deserialize)]
pub struct ReportedMove {
    pub seat: usize,
    pub mv: Value,
}

#[derive(Deserialize)]
pub struct ResultRequest {
    /// Which seat the caller played.
    pub seat: usize,
    pub moves: Vec<ReportedMove>,
}

/// Everything the replay and the payout need, taken out of the lock.
struct Ready {
    room_id: String,
    game: String,
    seats: HashMap<usize, Uuid>,
    moves: Vec<(usize, Value)>,
    seconds: u64,
}

pub async fn game_result(
    State(state): State<AppState>,
    ActiveUser(u): ActiveUser,
    Path(gid): Path<String>,
    AppJson(req): AppJson<ResultRequest>,
) -> AppResult<Json<Value>> {
    if req.seat > 1 || req.moves.len() > games::MAX_MOVES {
        return Err(AppError::bad_request("bad_result", "That doesn't look like a finished game."));
    }
    let moves: Vec<(usize, Value)> = req.moves.into_iter().map(|m| (m.seat, m.mv)).collect();
    let ready = {
        let mut map = state.games.games.lock().unwrap();
        let Some(g) = map.get_mut(&gid) else { return Err(AppError::not_found("We don't know that game.")) };
        if !g.players.contains(&u.id) {
            return Err(AppError::not_found("We don't know that game."));
        }
        if g.settled {
            return Ok(Json(json!({ "status": "checked", "coins_won": 0 })));
        }
        g.reports.insert(u.id, (req.seat, moves));
        if g.reports.len() < 2 {
            return Ok(Json(json!({ "status": "waiting" })));
        }
        g.settled = true;
        let (s0, m0) = &g.reports[&g.players[0]];
        let (s1, m1) = &g.reports[&g.players[1]];
        // Both phones must tell the same story, from different seats.
        if s0 == s1 || m0 != m1 {
            tracing::info!(gid = %gid, "game reports disagree");
            return Ok(Json(json!({ "status": "checked", "coins_won": 0, "note": "The two phones didn't agree." })));
        }
        let r = Ready {
            room_id: g.room_id.clone(),
            game: g.game.clone(),
            seats: HashMap::from([(*s0, g.players[0]), (*s1, g.players[1])]),
            moves: m0.clone(),
            seconds: g.started.elapsed().as_secs(),
        };
        // The moves aren't needed once the game is checked.
        g.reports.clear();
        r
    };
    let cfg = require_games(&state, &u, &ready.game).await?;
    let outcome = games::replay(&ready.game, &ready.moves);
    let winner = match outcome {
        Ok(Outcome::Win(seat)) => ready.seats[&seat],
        Ok(Outcome::Draw) => return Ok(Json(json!({ "status": "checked", "result": "draw", "coins_won": 0 }))),
        Err(e) => {
            tracing::info!(gid = %gid, error = %e, "game replay failed");
            return Ok(Json(json!({ "status": "checked", "coins_won": 0, "note": "That game didn't follow the rules." })));
        }
    };
    let loser = if ready.seats[&0] == winner { ready.seats[&1] } else { ready.seats[&0] };
    let coins = pay(&state, &cfg, &gid, &ready, winner, loser).await?;
    Ok(Json(json!({
        "status": "checked",
        "result": if winner == u.id { "win" } else { "loss" },
        "coins_won": if winner == u.id { coins } else { 0 },
    })))
}

/// Pays the winner, unless the game looks like two accounts farming coins.
async fn pay(state: &AppState, cfg: &Value, gid: &str, g: &Ready, winner: Uuid, loser: Uuid) -> AppResult<i32> {
    let win_coins = cfg_int(cfg, "win_coins", 2, 0, 100);
    let max_per_day = i64::from(cfg_int(cfg, "max_per_day", 10, 0, 1000));
    let per_pair = i64::from(cfg_int(cfg, "per_pair_per_day", 2, 0, 100));
    let min_seconds = cfg_int(cfg, "min_seconds", 20, 0, 3600) as u64;
    let min_moves = cfg_int(cfg, "min_moves", 5, 1, 1000) as usize;
    if win_coins == 0 || g.seconds < min_seconds || g.moves.len() < min_moves {
        return Ok(0);
    }
    let shared: (i64,) = sqlx::query_as(
        "SELECT count(*) FROM devices a JOIN devices b ON a.device_id = b.device_id WHERE a.user_id = $1 AND b.user_id = $2",
    )
    .bind(winner)
    .bind(loser)
    .fetch_one(&state.db)
    .await?;
    if shared.0 > 0 {
        return Ok(0);
    }
    let mut tx = state.db.begin().await?;
    // One payout per winner at a time, so parallel games can't race past the cap.
    sqlx::query("SELECT id FROM users WHERE id = $1 AND status = 'active' FOR UPDATE").bind(winner).fetch_optional(&mut *tx).await?;
    let today: (i64, i64) = sqlx::query_as(
        "SELECT count(*), count(*) FILTER (WHERE loser = $2)
           FROM game_rewards WHERE winner = $1 AND created_at > now() - interval '24 hours'",
    )
    .bind(winner)
    .bind(loser)
    .fetch_one(&mut *tx)
    .await?;
    let reverse: (i64,) = sqlx::query_as("SELECT count(*) FROM game_rewards WHERE winner = $2 AND loser = $1 AND created_at > now() - interval '24 hours'")
        .bind(winner)
        .bind(loser)
        .fetch_one(&mut *tx)
        .await?;
    if today.0 >= max_per_day || today.1 + reverse.0 >= per_pair {
        return Ok(0);
    }
    let fresh = sqlx::query(
        "INSERT INTO game_rewards (gid, room_id, game, winner, loser, coins) VALUES ($1, $2, $3, $4, $5, $6) ON CONFLICT DO NOTHING",
    )
    .bind(gid)
    .bind(&g.room_id)
    .bind(&g.game)
    .bind(winner)
    .bind(loser)
    .bind(win_coins)
    .execute(&mut *tx)
    .await?;
    if fresh.rows_affected() == 0 {
        return Ok(0);
    }
    let paid = sqlx::query("UPDATE users SET coins = coins + $2 WHERE id = $1 AND status = 'active'").bind(winner).bind(win_coins).execute(&mut *tx).await?;
    if paid.rows_affected() == 0 {
        return Ok(0);
    }
    sqlx::query("INSERT INTO coin_ledger (id, user_id, delta, reason, ref) VALUES ($1, $2, $3, 'game_win', $4)")
        .bind(Uuid::new_v4())
        .bind(winner)
        .bind(win_coins)
        .bind(gid)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(win_coins)
}
