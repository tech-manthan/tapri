//! Checkers (English draughts). Mirrors app/lib/games/engines/checkers.dart.

use std::collections::HashSet;

use serde_json::Value;

use super::{Outcome, Rules};

#[derive(Clone, Copy, PartialEq)]
struct Piece {
    seat: usize,
    king: bool,
}

const DRAW_AFTER: u32 = 50;

pub struct Checkers {
    board: [Option<Piece>; 64],
    turn: usize,
    quiet: u32,
    out: Option<Outcome>,
}

impl Checkers {
    pub fn new() -> Self {
        let mut board = [None; 64];
        for r in 0..8 {
            for c in 0..8 {
                if (r + c) % 2 == 1 {
                    if r < 3 {
                        board[r * 8 + c] = Some(Piece { seat: 1, king: false });
                    }
                    if r > 4 {
                        board[r * 8 + c] = Some(Piece { seat: 0, king: false });
                    }
                }
            }
        }
        Self { board, turn: 0, quiet: 0, out: None }
    }

    fn dirs(p: Piece) -> &'static [(i64, i64)] {
        if p.king {
            &[(-1, -1), (-1, 1), (1, -1), (1, 1)]
        } else if p.seat == 0 {
            &[(-1, -1), (-1, 1)]
        } else {
            &[(1, -1), (1, 1)]
        }
    }

    fn crowns(p: Piece, sq: usize) -> bool {
        !p.king && if p.seat == 0 { sq / 8 == 0 } else { sq / 8 == 7 }
    }

    fn on(r: i64, c: i64) -> bool {
        (0..8).contains(&r) && (0..8).contains(&c)
    }

    fn legal_moves(&self, seat: usize) -> Vec<Vec<usize>> {
        let mut jumps = vec![];
        for sq in 0..64 {
            if let Some(p) = self.board[sq] {
                if p.seat == seat {
                    self.jumps_from(sq, p, &mut vec![sq], &HashSet::new(), &mut jumps);
                }
            }
        }
        if !jumps.is_empty() {
            return jumps;
        }
        let mut steps = vec![];
        for sq in 0..64 {
            if let Some(p) = self.board[sq] {
                if p.seat != seat {
                    continue;
                }
                for &(dr, dc) in Self::dirs(p) {
                    let (r, c) = ((sq / 8) as i64 + dr, (sq % 8) as i64 + dc);
                    if Self::on(r, c) && self.board[(r * 8 + c) as usize].is_none() {
                        steps.push(vec![sq, (r * 8 + c) as usize]);
                    }
                }
            }
        }
        steps
    }

    fn jumps_from(&self, from: usize, p: Piece, path: &mut Vec<usize>, taken: &HashSet<usize>, out: &mut Vec<Vec<usize>>) {
        let at = *path.last().unwrap();
        let mut extended = false;
        for &(dr, dc) in Self::dirs(p) {
            let (mr, mc) = ((at / 8) as i64 + dr, (at % 8) as i64 + dc);
            let (lr, lc) = ((at / 8) as i64 + 2 * dr, (at % 8) as i64 + 2 * dc);
            if !Self::on(lr, lc) {
                continue;
            }
            let (mid, land) = ((mr * 8 + mc) as usize, (lr * 8 + lc) as usize);
            let Some(victim) = self.board[mid] else { continue };
            if victim.seat == p.seat || taken.contains(&mid) {
                continue;
            }
            if self.board[land].is_some() && land != from {
                continue;
            }
            extended = true;
            path.push(land);
            if Self::crowns(p, land) {
                out.push(path.clone());
            } else {
                let mut t = taken.clone();
                t.insert(mid);
                self.jumps_from(from, p, path, &t, out);
            }
            path.pop();
        }
        if !extended && path.len() > 1 {
            out.push(path.clone());
        }
    }
}

impl Rules for Checkers {
    fn play(&mut self, seat: usize, mv: &Value) -> Result<(), String> {
        if seat != self.turn {
            return Err("not your turn".into());
        }
        let path: Vec<usize> = match mv.get("p").and_then(Value::as_array) {
            Some(a) if (2..=12).contains(&a.len()) => a
                .iter()
                .map(|x| x.as_u64().filter(|&v| v < 64 && x.is_u64()).map(|v| v as usize))
                .collect::<Option<Vec<_>>>()
                .ok_or("bad square")?,
            _ => return Err("bad path".into()),
        };
        if !self.legal_moves(seat).contains(&path) {
            return Err("not allowed".into());
        }
        let mut p = self.board[path[0]].unwrap();
        self.board[path[0]] = None;
        let mut captured = false;
        for w in path.windows(2) {
            if (w[0] / 8).abs_diff(w[1] / 8) == 2 {
                self.board[(w[0] + w[1]) / 2] = None;
                captured = true;
            }
        }
        let last = *path.last().unwrap();
        if Self::crowns(p, last) {
            p.king = true;
        }
        self.board[last] = Some(p);
        self.quiet = if captured { 0 } else { self.quiet + 1 };
        let other = 1 - seat;
        if self.legal_moves(other).is_empty() {
            self.out = Some(Outcome::Win(seat));
        } else if self.quiet >= DRAW_AFTER {
            self.out = Some(Outcome::Draw);
        } else {
            self.turn = other;
        }
        Ok(())
    }
    fn outcome(&self) -> Option<Outcome> {
        self.out
    }
}
