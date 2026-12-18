//! Input checks: phone numbers, dates of birth, nicknames and a small content filter.
//!
//! The main chat filter runs on the phones (messages never reach this server).
//! This copy checks nicknames, interests, report details and grievance text.

use chrono::{Datelike, NaiveDate};
use once_cell::sync::Lazy;
use regex::Regex;

/// Normalise an Indian mobile number to E.164 (+91 followed by 10 digits starting 6-9).
pub fn normalize_phone(input: &str) -> Option<String> {
    let digits: String = input.chars().filter(|c| c.is_ascii_digit()).collect();
    let local = match digits.len() {
        10 => digits,
        12 if digits.starts_with("91") => digits[2..].to_string(),
        11 if digits.starts_with('0') => digits[1..].to_string(),
        _ => return None,
    };
    let first = local.chars().next()?;
    if !('6'..='9').contains(&first) {
        return None;
    }
    Some(format!("+91{local}"))
}

/// Whole years between `dob` and `today`.
pub fn age_on(dob: NaiveDate, today: NaiveDate) -> i32 {
    let mut age = today.year() - dob.year();
    if (today.month(), today.day()) < (dob.month(), dob.day()) {
        age -= 1;
    }
    age
}

static LINK: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r"(?i)(https?://|www\.|\b[a-z0-9-]+\.(com|in|net|org|me|io|app|xyz|co|link|ly)\b|t\.me/|wa\.me/)").unwrap()
});
static HANDLE: Lazy<Regex> = Lazy::new(|| Regex::new(r"(?i)(insta|ig|snap|telegram|whatsapp|watsapp)\s*[:@-]?\s*@?\w{3,}").unwrap());
static AT_HANDLE: Lazy<Regex> = Lazy::new(|| Regex::new(r"@[A-Za-z0-9_.]{3,}").unwrap());

/// Words blocked in nicknames and free text (English, Hindi in Latin script, Hinglish).
/// Kept short here; the app carries the fuller list and the server can add words via config.
const BLOCKED: &[&str] = &[
    "fuck", "fuk", "bitch", "slut", "whore", "rape", "nude", "nudes", "sex", "sexy", "porn", "dick", "pussy", "boobs",
    "chutiya", "chutiye", "madarchod", "mc", "bc", "behenchod", "bhenchod", "bhosdi", "bhosdike", "gaand", "gandu",
    "lund", "lauda", "randi", "harami", "kutta", "kutti", "kamina", "chod", "chodu",
];

/// Why a piece of text was refused.
#[derive(Debug, PartialEq, Eq)]
pub enum FilterHit {
    PhoneNumber,
    Link,
    Handle,
    BadWord,
}

/// Collapse common character swaps so "s3xy" or "f.u.c.k" are caught.
fn squash(text: &str) -> String {
    text.to_lowercase()
        .chars()
        .map(|c| match c {
            '0' => 'o',
            '1' | '!' => 'i',
            '3' => 'e',
            '4' | '@' => 'a',
            '5' | '$' => 's',
            '7' => 't',
            _ => c,
        })
        .collect()
}

pub fn check_text(text: &str) -> Result<(), FilterHit> {
    // Any script's digits count: "९८७६५४३२१०" is a phone number too.
    let digits = text.chars().filter(|c| c.is_numeric()).count();
    if digits >= 8 {
        return Err(FilterHit::PhoneNumber);
    }
    if LINK.is_match(text) {
        return Err(FilterHit::Link);
    }
    if HANDLE.is_match(text) || AT_HANDLE.is_match(text) {
        return Err(FilterHit::Handle);
    }
    let squashed = squash(text);
    let words: Vec<&str> = squashed.split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()).collect();
    let joined: String = squashed.chars().filter(|c| c.is_alphanumeric()).collect();
    for bad in BLOCKED {
        if words.iter().any(|w| w == bad) {
            return Err(FilterHit::BadWord);
        }
        // Spaced or dotted spellings of longer words ("f u c k", "s.e.x.y").
        if bad.len() >= 4 && joined.contains(bad) && !words.iter().any(|w| w.len() > bad.len() + 3 && w.contains(bad)) {
            return Err(FilterHit::BadWord);
        }
    }
    Ok(())
}

pub fn valid_nickname(nick: &str) -> Result<String, &'static str> {
    let n = nick.trim();
    let len = n.chars().count();
    if !(3..=20).contains(&len) {
        return Err("Nickname must be 3 to 20 characters.");
    }
    if !n.chars().all(|c| c.is_alphanumeric() || c == '_' || c == ' ' || c == '.') {
        return Err("Use letters, numbers, spaces, dots or underscores.");
    }
    if check_text(n).is_err() {
        return Err("Pick a different nickname.");
    }
    let flat: String = squash(n).chars().filter(|c| c.is_alphanumeric()).collect();
    if RESERVED.iter().any(|r| flat.contains(r)) {
        return Err("That name is kept for the Tapri team. Pick another.");
    }
    Ok(n.to_string())
}

/// Names a stranger could use to pass as staff or as the AI buddy.
const RESERVED: &[&str] = &["tapri", "admin", "support", "moderator", "official", "staff", "helpdesk", "buddy"];

/// A free-text place name: letters (any script), spaces and a little punctuation,
/// and nothing the contact filter catches.
pub fn valid_region(region: &str) -> Result<Option<String>, &'static str> {
    let r = region.trim();
    if r.is_empty() {
        return Ok(None);
    }
    if r.chars().count() > 40 {
        return Err("Keep the place name under 40 characters.");
    }
    // Indian scripts need their vowel signs and viramas, which aren't "alphabetic".
    let indic_mark = |c: char| ('\u{0900}'..='\u{0DFF}').contains(&c) && !c.is_numeric();
    if !r.chars().all(|c| c.is_alphabetic() || indic_mark(c) || c == ' ' || c == ',' || c == '-' || c == '.' || c == '\'') {
        return Err("Use only letters for your city or state.");
    }
    if check_text(r).is_err() {
        return Err("Pick a different place name.");
    }
    Ok(Some(r.to_string()))
}

pub fn clean_tags(items: &[String], max: usize, max_len: usize) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for raw in items {
        let t = raw.trim();
        if t.is_empty() || t.chars().count() > max_len || check_text(t).is_err() {
            continue;
        }
        if !out.iter().any(|o| o.eq_ignore_ascii_case(t)) {
            out.push(t.to_string());
        }
        if out.len() == max {
            break;
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn phones() {
        assert_eq!(normalize_phone("98765 43210").as_deref(), Some("+919876543210"));
        assert_eq!(normalize_phone("+91 98765-43210").as_deref(), Some("+919876543210"));
        assert_eq!(normalize_phone("09876543210").as_deref(), Some("+919876543210"));
        assert_eq!(normalize_phone("12345 67890"), None);
        assert_eq!(normalize_phone("98765"), None);
    }

    #[test]
    fn ages() {
        let d = |s: &str| NaiveDate::parse_from_str(s, "%Y-%m-%d").unwrap();
        assert_eq!(age_on(d("2008-12-19"), d("2026-12-18")), 17);
        assert_eq!(age_on(d("2008-12-18"), d("2026-12-18")), 18);
        assert_eq!(age_on(d("2000-01-01"), d("2026-12-18")), 26);
    }

    #[test]
    fn filter_catches_contact_details_and_abuse() {
        assert_eq!(check_text("call me 9876543210"), Err(FilterHit::PhoneNumber));
        assert_eq!(check_text("see www.example.com"), Err(FilterHit::Link));
        assert_eq!(check_text("insta @riya_123"), Err(FilterHit::Handle));
        assert_eq!(check_text("you are a chutiya"), Err(FilterHit::BadWord));
        assert_eq!(check_text("f u c k"), Err(FilterHit::BadWord));
        assert_eq!(check_text("S3XY"), Err(FilterHit::BadWord));
        assert!(check_text("Kohli or Rohit?").is_ok());
        assert!(check_text("I love cricket and coding").is_ok());
        assert!(check_text("Essex is in England").is_ok());
    }

    #[test]
    fn nicknames() {
        assert_eq!(valid_nickname(" ChaiCoder ").unwrap(), "ChaiCoder");
        assert!(valid_nickname("ab").is_err());
        assert!(valid_nickname("sexy_girl").is_err());
        assert!(valid_nickname("call9876543210").is_err());
        // Devanagari digits are still a phone number.
        assert!(valid_nickname("call ९८७६५४३२१०").is_err());
        // Passing as staff or as the AI buddy.
        assert!(valid_nickname("Tapri Support").is_err());
        assert!(valid_nickname("ADM1N").is_err());
        assert!(valid_nickname("Tapri Buddy").is_err());
        assert!(valid_nickname("Riya").is_ok());
    }

    #[test]
    fn regions() {
        assert_eq!(valid_region(" Pune, Maharashtra ").unwrap().as_deref(), Some("Pune, Maharashtra"));
        assert_eq!(valid_region("").unwrap(), None);
        assert_eq!(valid_region("दिल्ली").unwrap().as_deref(), Some("दिल्ली"));
        assert!(valid_region("insta riya.k 98765 43210").is_err());
        assert!(valid_region("www.example.com").is_err());
    }

    #[test]
    fn tags() {
        let v = vec!["Cricket".into(), "cricket".into(), " ".into(), "Coding".into(), "porn".into()];
        assert_eq!(clean_tags(&v, 10, 24), vec!["Cricket", "Coding"]);
    }
}
