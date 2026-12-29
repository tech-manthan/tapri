//! The server's copy of the rules of Tapri's coin games.
//!
//! Games are played phone to phone over the chat's data channel, with the
//! rules in the app. When a game can earn coins, both phones send the
//! finished game's moves here and this module replays them. Coins are only
//! paid when both lists match and the replay ends in the result they claim.
//! The app's tests write random finished games to `shared/game_vectors.json`
//! and this module's tests replay every one, so the two sets of rules agree.

mod board;
mod checkers;
mod chess;
mod sealed;

use serde_json::Value;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Outcome {
    Win(usize),
    Draw,
}

/// One game's rules. `play` checks a move and applies it, or says why not.
pub trait Rules: Send {
    fn play(&mut self, seat: usize, mv: &Value) -> Result<(), String>;
    fn outcome(&self) -> Option<Outcome>;
}

/// Games that can earn coins. Each is for exactly two players.
pub const RATED: &[&str] = &[
    "tictactoe", "four_in_row", "five_in_row", "dots_boxes", "reversi", "checkers", "chess", "pallanguzhi", "rps", "hand_cricket",
];

pub fn new_game(key: &str) -> Option<Box<dyn Rules>> {
    Some(match key {
        "tictactoe" => Box::new(board::TicTacToe::new()),
        "four_in_row" => Box::new(board::KInRow::new(7, 6, 4, true)),
        "five_in_row" => Box::new(board::KInRow::new(13, 13, 5, false)),
        "dots_boxes" => Box::new(board::DotsAndBoxes::new()),
        "reversi" => Box::new(board::Reversi::new()),
        "pallanguzhi" => Box::new(board::Pallanguzhi::new()),
        "checkers" => Box::new(checkers::Checkers::new()),
        "chess" => Box::new(chess::Chess::new()),
        "rps" => Box::new(sealed::Rps::new()),
        "hand_cricket" => Box::new(sealed::HandCricket::new()),
        _ => return None,
    })
}

/// Longest game we'll replay.
pub const MAX_MOVES: usize = 2000;

/// Replays a finished game. Errors when a move isn't allowed, the game
/// carries on after it ended, or it never ends.
pub fn replay(key: &str, moves: &[(usize, Value)]) -> Result<Outcome, String> {
    let mut g = new_game(key).ok_or("unknown game")?;
    if moves.len() > MAX_MOVES {
        return Err("too many moves".into());
    }
    for (i, (seat, mv)) in moves.iter().enumerate() {
        if *seat > 1 {
            return Err(format!("move {i}: no such seat"));
        }
        if g.outcome().is_some() {
            return Err(format!("move {i}: the game was already over"));
        }
        g.play(*seat, mv).map_err(|e| format!("move {i}: {e}"))?;
    }
    g.outcome().ok_or_else(|| "the game isn't finished".into())
}

// Helpers for reading moves, which come from phones and are not trusted.
pub(crate) fn int(mv: &Value, k: &str, min: i64, max: i64) -> Result<i64, String> {
    match mv.get(k).and_then(Value::as_i64) {
        Some(v) if (min..=max).contains(&v) && mv.get(k).is_some_and(|x| x.is_i64() || x.is_u64()) => Ok(v),
        _ => Err(format!("bad {k}")),
    }
}

pub(crate) fn text<'a>(mv: &'a Value, k: &str, max_len: usize) -> Result<&'a str, String> {
    match mv.get(k).and_then(Value::as_str) {
        Some(s) if s.chars().count() <= max_len => Ok(s),
        _ => Err(format!("bad {k}")),
    }
}

/// Most points wins; equal is a draw.
pub(crate) fn by_score(a: i64, b: i64) -> Outcome {
    match a.cmp(&b) {
        std::cmp::Ordering::Greater => Outcome::Win(0),
        std::cmp::Ordering::Less => Outcome::Win(1),
        std::cmp::Ordering::Equal => Outcome::Draw,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[derive(serde::Deserialize)]
    struct Vector {
        game: String,
        moves: Vec<VMove>,
        winners: Vec<usize>,
        draw: bool,
    }
    #[derive(serde::Deserialize)]
    struct VMove {
        seat: usize,
        mv: Value,
    }

    #[test]
    fn every_dart_game_replays_to_the_same_result() {
        let raw = std::fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/../shared/game_vectors.json")).expect("vectors");
        let vectors: Vec<Vector> = serde_json::from_str(&raw).expect("json");
        assert!(vectors.len() > 200);
        let mut seen = std::collections::HashSet::new();
        for (i, v) in vectors.iter().enumerate() {
            seen.insert(v.game.clone());
            let moves: Vec<(usize, Value)> = v.moves.iter().map(|m| (m.seat, m.mv.clone())).collect();
            let got = replay(&v.game, &moves).unwrap_or_else(|e| panic!("vector {i} ({}): {e}", v.game));
            let want = if v.draw { Outcome::Draw } else { Outcome::Win(v.winners[0]) };
            assert_eq!(got, want, "vector {i} ({})", v.game);
            // Cutting the last move off leaves an unfinished game.
            assert!(replay(&v.game, &moves[..moves.len() - 1]).is_err(), "vector {i} ({}) short", v.game);
        }
        for g in RATED {
            assert!(seen.contains(*g), "no vectors for {g}");
        }
    }

    #[test]
    fn moves_after_the_end_are_refused() {
        let w = |c: i64| serde_json::json!({ "c": c });
        let mut moves = vec![(0, w(0)), (1, w(3)), (0, w(1)), (1, w(4)), (0, w(2))];
        assert_eq!(replay("tictactoe", &moves), Ok(Outcome::Win(0)));
        moves.push((1, w(5)));
        assert!(replay("tictactoe", &moves).is_err());
    }

    #[test]
    fn bad_moves_are_refused() {
        let j = |v: serde_json::Value| v;
        for (game, mv) in [
            ("tictactoe", j(serde_json::json!({ "c": 9 }))),
            ("tictactoe", j(serde_json::json!({ "c": "1" }))),
            ("tictactoe", j(serde_json::json!({ "c": 1.0 }))),
            ("four_in_row", j(serde_json::json!({ "c": -1 }))),
            ("chess", j(serde_json::json!({ "u": "e2e5" }))),
            ("chess", j(serde_json::json!({ "u": "e1g1" }))),
            ("checkers", j(serde_json::json!({ "p": [40, 32] }))),
            ("checkers", j(serde_json::json!({ "p": [40, 33, 26] }))),
            ("rps", j(serde_json::json!({ "h": "x" }))),
            ("hand_cricket", j(serde_json::json!({ "n": 7 }))),
            ("pallanguzhi", j(serde_json::json!({ "p": 9 }))),
        ] {
            let mut g = new_game(game).unwrap();
            assert!(g.play(0, &mv).is_err(), "{game} {mv}");
        }
        // Out of turn.
        let mut g = new_game("tictactoe").unwrap();
        assert!(g.play(1, &serde_json::json!({ "c": 0 })).is_err());
        assert!(replay("nope", &[]).is_err());
    }
}
