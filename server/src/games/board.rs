//! Board games: tic-tac-toe, k in a row, dots and boxes, reversi and
//! pallanguzhi. Each mirrors app/lib/games/engines/board.dart exactly.

use serde_json::Value;

use super::{by_score, int, Outcome, Rules};

fn turn_check(turn: usize, seat: usize) -> Result<(), String> {
    if seat == turn {
        Ok(())
    } else {
        Err("not your turn".into())
    }
}

pub struct TicTacToe {
    cells: [Option<usize>; 9],
    turn: usize,
    out: Option<Outcome>,
}

impl TicTacToe {
    pub fn new() -> Self {
        Self { cells: [None; 9], turn: 0, out: None }
    }
}

const LINES: [[usize; 3]; 8] = [[0, 1, 2], [3, 4, 5], [6, 7, 8], [0, 3, 6], [1, 4, 7], [2, 5, 8], [0, 4, 8], [2, 4, 6]];

impl Rules for TicTacToe {
    fn play(&mut self, seat: usize, mv: &Value) -> Result<(), String> {
        turn_check(self.turn, seat)?;
        let c = int(mv, "c", 0, 8)? as usize;
        if self.cells[c].is_some() {
            return Err("taken".into());
        }
        self.cells[c] = Some(seat);
        if LINES.iter().any(|l| l.iter().all(|&i| self.cells[i] == Some(seat))) {
            self.out = Some(Outcome::Win(seat));
        } else if self.cells.iter().all(Option::is_some) {
            self.out = Some(Outcome::Draw);
        } else {
            self.turn = 1 - seat;
        }
        Ok(())
    }
    fn outcome(&self) -> Option<Outcome> {
        self.out
    }
}

pub struct KInRow {
    cols: usize,
    rows: usize,
    k: usize,
    gravity: bool,
    cells: Vec<Option<usize>>,
    turn: usize,
    out: Option<Outcome>,
}

impl KInRow {
    pub fn new(cols: usize, rows: usize, k: usize, gravity: bool) -> Self {
        Self { cols, rows, k, gravity, cells: vec![None; cols * rows], turn: 0, out: None }
    }

    fn landing(&self, col: usize) -> Option<usize> {
        (0..self.rows).rev().map(|r| r * self.cols + col).find(|&i| self.cells[i].is_none())
    }

    fn wins(&self, cell: usize, seat: usize) -> bool {
        let (r0, c0) = ((cell / self.cols) as i64, (cell % self.cols) as i64);
        for (dr, dc) in [(0i64, 1i64), (1, 0), (1, 1), (1, -1)] {
            let mut n = 1;
            for s in [1i64, -1] {
                let (mut r, mut c) = (r0 + dr * s, c0 + dc * s);
                while r >= 0 && r < self.rows as i64 && c >= 0 && c < self.cols as i64 && self.cells[(r * self.cols as i64 + c) as usize] == Some(seat) {
                    n += 1;
                    r += dr * s;
                    c += dc * s;
                }
            }
            if n >= self.k {
                return true;
            }
        }
        false
    }
}

impl Rules for KInRow {
    fn play(&mut self, seat: usize, mv: &Value) -> Result<(), String> {
        turn_check(self.turn, seat)?;
        let max = if self.gravity { self.cols } else { self.cols * self.rows } as i64 - 1;
        let c = int(mv, "c", 0, max)? as usize;
        let cell = if self.gravity {
            self.landing(c).ok_or("column full")?
        } else {
            if self.cells[c].is_some() {
                return Err("taken".into());
            }
            c
        };
        self.cells[cell] = Some(seat);
        if self.wins(cell, seat) {
            self.out = Some(Outcome::Win(seat));
        } else if self.cells.iter().all(Option::is_some) {
            self.out = Some(Outcome::Draw);
        } else {
            self.turn = 1 - seat;
        }
        Ok(())
    }
    fn outcome(&self) -> Option<Outcome> {
        self.out
    }
}

/// 4 by 4 boxes. Lines 0..19 horizontal (r*4+c), 20..39 vertical (20+r*5+c).
pub struct DotsAndBoxes {
    lines: [bool; 40],
    boxes: [Option<usize>; 16],
    scores: [i64; 2],
    turn: usize,
    out: Option<Outcome>,
}

impl DotsAndBoxes {
    pub fn new() -> Self {
        Self { lines: [false; 40], boxes: [None; 16], scores: [0, 0], turn: 0, out: None }
    }
    fn closed(&self, r: usize, c: usize) -> bool {
        let h = |r: usize, c: usize| r * 4 + c;
        let v = |r: usize, c: usize| 20 + r * 5 + c;
        self.lines[h(r, c)] && self.lines[h(r + 1, c)] && self.lines[v(r, c)] && self.lines[v(r, c + 1)]
    }
}

impl Rules for DotsAndBoxes {
    fn play(&mut self, seat: usize, mv: &Value) -> Result<(), String> {
        turn_check(self.turn, seat)?;
        let l = int(mv, "l", 0, 39)? as usize;
        if self.lines[l] {
            return Err("drawn".into());
        }
        self.lines[l] = true;
        let mut gained = 0;
        for r in 0..4 {
            for c in 0..4 {
                if self.boxes[r * 4 + c].is_none() && self.closed(r, c) {
                    self.boxes[r * 4 + c] = Some(seat);
                    gained += 1;
                }
            }
        }
        self.scores[seat] += gained;
        if self.lines.iter().all(|&x| x) {
            self.out = Some(by_score(self.scores[0], self.scores[1]));
        } else if gained == 0 {
            self.turn = 1 - seat;
        }
        Ok(())
    }
    fn outcome(&self) -> Option<Outcome> {
        self.out
    }
}

pub struct Reversi {
    cells: [Option<usize>; 64],
    turn: usize,
    out: Option<Outcome>,
}

impl Reversi {
    pub fn new() -> Self {
        let mut cells = [None; 64];
        cells[27] = Some(1);
        cells[36] = Some(1);
        cells[28] = Some(0);
        cells[35] = Some(0);
        Self { cells, turn: 0, out: None }
    }

    fn flips(&self, cell: usize, seat: usize) -> Vec<usize> {
        if self.cells[cell].is_some() {
            return vec![];
        }
        let mut out = vec![];
        let (r0, c0) = ((cell / 8) as i64, (cell % 8) as i64);
        for (dr, dc) in [(-1i64, -1i64), (-1, 0), (-1, 1), (0, -1), (0, 1), (1, -1), (1, 0), (1, 1)] {
            let mut run = vec![];
            let (mut r, mut c) = (r0 + dr, c0 + dc);
            while (0..8).contains(&r) && (0..8).contains(&c) && self.cells[(r * 8 + c) as usize] == Some(1 - seat) {
                run.push((r * 8 + c) as usize);
                r += dr;
                c += dc;
            }
            if !run.is_empty() && (0..8).contains(&r) && (0..8).contains(&c) && self.cells[(r * 8 + c) as usize] == Some(seat) {
                out.extend(run);
            }
        }
        out
    }

    fn has_move(&self, seat: usize) -> bool {
        (0..64).any(|c| !self.flips(c, seat).is_empty())
    }

    fn count(&self, seat: usize) -> i64 {
        self.cells.iter().filter(|&&c| c == Some(seat)).count() as i64
    }
}

impl Rules for Reversi {
    fn play(&mut self, seat: usize, mv: &Value) -> Result<(), String> {
        turn_check(self.turn, seat)?;
        if mv.get("a").and_then(Value::as_str) == Some("pass") {
            if self.has_move(seat) {
                return Err("can't pass with a move".into());
            }
        } else {
            let c = int(mv, "c", 0, 63)? as usize;
            let f = self.flips(c, seat);
            if f.is_empty() {
                return Err("flips nothing".into());
            }
            for x in f {
                self.cells[x] = Some(seat);
            }
            self.cells[c] = Some(seat);
        }
        if !self.has_move(0) && !self.has_move(1) {
            self.out = Some(by_score(self.count(0), self.count(1)));
        } else {
            self.turn = 1 - seat;
        }
        Ok(())
    }
    fn outcome(&self) -> Option<Outcome> {
        self.out
    }
}

/// See the Dart rules for how sowing works.
pub struct Pallanguzhi {
    pits: [i64; 14],
    stores: [i64; 2],
    turn: usize,
    out: Option<Outcome>,
}

const START: i64 = 5;
const MAX_STEPS: i64 = 2000;

impl Pallanguzhi {
    pub fn new() -> Self {
        Self { pits: [START; 14], stores: [0, 0], turn: 0, out: None }
    }
    fn side(&self, seat: usize) -> i64 {
        self.pits[seat * 7..seat * 7 + 7].iter().sum()
    }
}

impl Rules for Pallanguzhi {
    fn play(&mut self, seat: usize, mv: &Value) -> Result<(), String> {
        turn_check(self.turn, seat)?;
        let p = int(mv, "p", 0, 6)? as usize;
        let mut pos = seat * 7 + p;
        if self.pits[pos] == 0 {
            return Err("empty pit".into());
        }
        let mut hand = self.pits[pos];
        self.pits[pos] = 0;
        let mut steps = 0;
        while steps < MAX_STEPS {
            while hand > 0 {
                pos = (pos + 1) % 14;
                self.pits[pos] += 1;
                hand -= 1;
                steps += 1;
            }
            let next = (pos + 1) % 14;
            if self.pits[next] > 0 {
                hand = self.pits[next];
                self.pits[next] = 0;
                pos = next;
                continue;
            }
            let take = (next + 1) % 14;
            self.stores[seat] += self.pits[take];
            self.pits[take] = 0;
            break;
        }
        let other = 1 - seat;
        if self.side(other) == 0 {
            self.stores[0] += self.side(0);
            self.stores[1] += self.side(1);
            self.pits = [0; 14];
            self.out = Some(by_score(self.stores[0], self.stores[1]));
        } else {
            self.turn = other;
        }
        Ok(())
    }
    fn outcome(&self) -> Option<Outcome> {
        self.out
    }
}
