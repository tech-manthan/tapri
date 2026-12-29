//! Chess, checked with the cozy-chess move generator. The draw rules follow
//! the app's chess library exactly: threefold repetition compares the board,
//! side to move, castling rights and the en passant square (set after every
//! two-square pawn move, as that library does), and "too little material"
//! means the same three cases it uses.

use std::collections::HashMap;

use cozy_chess::{util::parse_uci_move, Board, Color, Piece, Rank, Square};
use serde_json::Value;

use super::{text, Outcome, Rules};

pub struct Chess {
    board: Board,
    seen: HashMap<String, u32>,
    out: Option<Outcome>,
}

impl Chess {
    pub fn new() -> Self {
        let board = Board::default();
        let mut seen = HashMap::new();
        seen.insert(key(&board, None), 1);
        Self { board, seen, out: None }
    }
}

/// The position as the app's library compares it for repetition.
fn key(board: &Board, ep: Option<Square>) -> String {
    let fen = board.to_string();
    let parts: Vec<&str> = fen.split(' ').collect();
    format!("{} {} {} {}", parts[0], parts[1], parts[2], ep.map(|s| s.to_string()).unwrap_or_else(|| "-".into()))
}

fn uci_shape(u: &str) -> bool {
    let b = u.as_bytes();
    (b.len() == 4 || b.len() == 5)
        && (b'a'..=b'h').contains(&b[0])
        && (b'1'..=b'8').contains(&b[1])
        && (b'a'..=b'h').contains(&b[2])
        && (b'1'..=b'8').contains(&b[3])
        && (b.len() == 4 || b"qrbn".contains(&b[4]))
}

fn insufficient(board: &Board) -> bool {
    let occupied = board.occupied();
    let n = occupied.len();
    if n == 2 {
        return true;
    }
    let bishops = board.pieces(Piece::Bishop);
    let knights = board.pieces(Piece::Knight);
    if n == 3 && (bishops.len() == 1 || knights.len() == 1) {
        return true;
    }
    if !bishops.is_empty() && n == bishops.len() + 2 {
        let colors: Vec<usize> = bishops.into_iter().map(|sq| (sq.file() as usize + sq.rank() as usize) % 2).collect();
        return colors.iter().all(|&c| c == colors[0]);
    }
    false
}

impl Rules for Chess {
    fn play(&mut self, seat: usize, mv: &Value) -> Result<(), String> {
        let to_move = if self.board.side_to_move() == Color::White { 0 } else { 1 };
        if seat != to_move {
            return Err("not your turn".into());
        }
        let u = text(mv, "u", 5)?;
        if !uci_shape(u) {
            return Err("bad move".into());
        }
        let m = parse_uci_move(&self.board, u).map_err(|_| "bad move")?;
        let pawn = self.board.piece_on(m.from) == Some(Piece::Pawn);
        // A pawn reaching the last rank must say what it becomes.
        let last_rank = if seat == 0 { Rank::Eighth } else { Rank::First };
        if pawn && m.to.rank() == last_rank && m.promotion.is_none() {
            return Err("needs a promotion".into());
        }
        self.board.try_play(m).map_err(|_| "not allowed")?;
        let ep = if pawn && (m.from.rank() as i32 - m.to.rank() as i32).abs() == 2 {
            let mid = (m.from.rank() as usize + m.to.rank() as usize) / 2;
            Some(Square::new(m.from.file(), Rank::index(mid)))
        } else {
            None
        };
        let count = self.seen.entry(key(&self.board, ep)).or_insert(0);
        *count += 1;
        let repeated = *count >= 3;
        let mut any = false;
        self.board.generate_moves(|_| {
            any = true;
            true
        });
        if !any {
            self.out = Some(if self.board.checkers().is_empty() { Outcome::Draw } else { Outcome::Win(seat) });
        } else if self.board.halfmove_clock() >= 100 || insufficient(&self.board) || repeated {
            self.out = Some(Outcome::Draw);
        }
        Ok(())
    }
    fn outcome(&self) -> Option<Outcome> {
        self.out
    }
}
