//! Games where both players pick at once. The phones exchange hashes first;
//! the moves arrive here in seat order, round by round.

use serde_json::Value;

use super::{by_score, int, text, Outcome, Rules};

pub struct Rps {
    wins: [i64; 2],
    picks: [Option<char>; 2],
    rounds: u32,
    out: Option<Outcome>,
}

impl Rps {
    pub fn new() -> Self {
        Self { wins: [0, 0], picks: [None, None], rounds: 0, out: None }
    }
}

fn beats(a: char, b: char) -> i32 {
    if a == b {
        0
    } else if (a == 'r' && b == 's') || (a == 'p' && b == 'r') || (a == 's' && b == 'p') {
        1
    } else {
        -1
    }
}

impl Rules for Rps {
    fn play(&mut self, seat: usize, mv: &Value) -> Result<(), String> {
        if self.picks[seat].is_some() {
            return Err("already picked".into());
        }
        let h = text(mv, "h", 1)?;
        let c = match h {
            "r" | "p" | "s" => h.chars().next().unwrap(),
            _ => return Err("bad hand".into()),
        };
        self.picks[seat] = Some(c);
        if let [Some(a), Some(b)] = self.picks {
            self.picks = [None, None];
            self.rounds += 1;
            match beats(a, b) {
                1 => self.wins[0] += 1,
                -1 => self.wins[1] += 1,
                _ => {}
            }
            if self.wins[0] >= 3 || self.wins[1] >= 3 || self.rounds >= 15 {
                self.out = Some(by_score(self.wins[0], self.wins[1]));
            }
        }
        Ok(())
    }
    fn outcome(&self) -> Option<Outcome> {
        self.out
    }
}

const BALLS: u32 = 12;

pub struct HandCricket {
    runs: [i64; 2],
    innings: usize,
    ball: u32,
    shown: [Option<i64>; 2],
    out: Option<Outcome>,
}

impl HandCricket {
    pub fn new() -> Self {
        Self { runs: [0, 0], innings: 0, ball: 0, shown: [None, None], out: None }
    }
}

impl Rules for HandCricket {
    fn play(&mut self, seat: usize, mv: &Value) -> Result<(), String> {
        if self.shown[seat].is_some() {
            return Err("already picked".into());
        }
        self.shown[seat] = Some(int(mv, "n", 1, 6)?);
        if let [Some(a), Some(b)] = self.shown {
            self.shown = [None, None];
            let batter = self.innings;
            let (bat, bowl) = if batter == 0 { (a, b) } else { (b, a) };
            self.ball += 1;
            let out = bat == bowl;
            if !out {
                self.runs[batter] += bat;
            }
            let chased = self.innings == 1 && self.runs[1] > self.runs[0];
            if out || self.ball >= BALLS || chased {
                if self.innings == 0 {
                    self.innings = 1;
                    self.ball = 0;
                } else {
                    self.out = Some(by_score(self.runs[0], self.runs[1]));
                }
            }
        }
        Ok(())
    }
    fn outcome(&self) -> Option<Outcome> {
        self.out
    }
}
