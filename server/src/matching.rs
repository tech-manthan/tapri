//! In-memory matching queue.
//!
//! One instance per server process. Pairs waiting users by mode, blocks, recent
//! skips and (when the flags allow) shared interests, language, mood, region and
//! age range. For several server instances, swap this for a Redis-backed queue
//! with the same interface.

use std::collections::{HashMap, HashSet, VecDeque};
use std::sync::Mutex;
use std::time::{Duration, Instant};
use uuid::Uuid;

/// Don't rematch the same two people for this long after one skips the other.
pub const RECENT_PAIR_WINDOW: Duration = Duration::from_secs(10 * 60);
/// Drop a waiting ticket if the phone stops polling for this long.
pub const TICKET_TTL: Duration = Duration::from_secs(30);

#[derive(Clone, Debug, Default)]
pub struct Ticket {
    pub user_id: Uuid,
    pub mode: String,
    pub interests: Vec<String>,
    pub languages: Vec<String>,
    pub mood: Option<String>,
    pub region: Option<String>,
    pub age: Option<i32>,
    /// Only match someone sharing at least one interest (Plus, interest_matching flag).
    pub require_shared_interest: bool,
    /// Wanted region of the other person (Plus filter).
    pub want_region: Option<String>,
    /// Wanted age range of the other person (Plus filter).
    pub want_age: Option<(i32, i32)>,
    pub want_verified: bool,
    pub verified: bool,
    /// Boosted users are matched first.
    pub boosted: bool,
    /// Users who blocked this user or whom this user blocked.
    pub excluded: HashSet<Uuid>,
    /// A timed event: only people in the same event are matched.
    pub event: Option<Uuid>,
}

#[derive(Clone, Debug)]
struct Waiting {
    ticket: Ticket,
    joined: Instant,
    last_seen: Instant,
}

/// Outcome of a join.
#[derive(Debug, PartialEq)]
pub enum JoinOutcome {
    /// Paired with this waiting user.
    Paired(Uuid),
    /// Now waiting.
    Waiting,
}

#[derive(Default)]
struct Inner {
    queue: Vec<Waiting>,
    recent: HashMap<(Uuid, Uuid), Instant>,
}

#[derive(Default)]
pub struct Matcher {
    inner: Mutex<Inner>,
}

fn key(a: Uuid, b: Uuid) -> (Uuid, Uuid) {
    if a < b { (a, b) } else { (b, a) }
}

fn lower(v: &[String]) -> HashSet<String> {
    v.iter().map(|s| s.to_lowercase()).collect()
}

fn one_side_ok(me: &Ticket, other: &Ticket) -> bool {
    if me.excluded.contains(&other.user_id) {
        return false;
    }
    if me.require_shared_interest && lower(&me.interests).is_disjoint(&lower(&other.interests)) {
        return false;
    }
    if let Some(r) = &me.want_region {
        if other.region.as_deref().map(|o| !o.eq_ignore_ascii_case(r)).unwrap_or(true) {
            return false;
        }
    }
    if let Some((lo, hi)) = me.want_age {
        match other.age {
            Some(a) if a >= lo && a <= hi => {}
            _ => return false,
        }
    }
    if me.want_verified && !other.verified {
        return false;
    }
    true
}

/// Can `a` and `b` be paired? Both sides' filters must pass.
pub fn compatible(a: &Ticket, b: &Ticket) -> bool {
    a.user_id != b.user_id && a.mode == b.mode && a.event == b.event && one_side_ok(a, b) && one_side_ok(b, a)
}

/// Higher is a better match.
pub fn score(a: &Ticket, b: &Ticket) -> i32 {
    let shared_interests = lower(&a.interests).intersection(&lower(&b.interests)).count() as i32;
    let shared_lang = if lower(&a.languages).is_disjoint(&lower(&b.languages)) { 0 } else { 2 };
    let mood = match (&a.mood, &b.mood) {
        (Some(x), Some(y)) if x == y => 3,
        _ => 0,
    };
    shared_interests * 2 + shared_lang + mood
}

impl Matcher {
    pub fn new() -> Self {
        Self::default()
    }

    /// Add a user to the queue, or pair them straight away with the best waiting match.
    pub fn join(&self, ticket: Ticket) -> JoinOutcome {
        let now = Instant::now();
        let mut inner = self.inner.lock().unwrap();
        inner.queue.retain(|w| now.duration_since(w.last_seen) < TICKET_TTL && w.ticket.user_id != ticket.user_id);
        inner.recent.retain(|_, t| now.duration_since(*t) < RECENT_PAIR_WINDOW);

        let recent = &inner.recent;
        let best = inner
            .queue
            .iter()
            .enumerate()
            .filter(|(_, w)| compatible(&ticket, &w.ticket))
            .filter(|(_, w)| !recent.contains_key(&key(ticket.user_id, w.ticket.user_id)))
            // Boosted first, then best score, then whoever waited longest.
            .max_by(|(_, x), (_, y)| {
                (x.ticket.boosted, score(&ticket, &x.ticket), std::cmp::Reverse(x.joined))
                    .cmp(&(y.ticket.boosted, score(&ticket, &y.ticket), std::cmp::Reverse(y.joined)))
            })
            .map(|(i, _)| i);

        match best {
            Some(i) => {
                let other = inner.queue.remove(i);
                JoinOutcome::Paired(other.ticket.user_id)
            }
            None => {
                inner.queue.push(Waiting { ticket, joined: now, last_seen: now });
                JoinOutcome::Waiting
            }
        }
    }

    /// Mark a waiting user as still here. Returns how long they have waited, or None if not queued.
    pub fn touch(&self, user: Uuid) -> Option<Duration> {
        let now = Instant::now();
        let mut inner = self.inner.lock().unwrap();
        inner.queue.iter_mut().find(|w| w.ticket.user_id == user).map(|w| {
            w.last_seen = now;
            now.duration_since(w.joined)
        })
    }

    /// Whether a user is in the queue right now. Unlike `touch`, it doesn't
    /// count as them still being there.
    pub fn is_waiting(&self, user: Uuid) -> bool {
        let now = Instant::now();
        self.inner.lock().unwrap().queue.iter().any(|w| w.ticket.user_id == user && now.duration_since(w.last_seen) < TICKET_TTL)
    }

    pub fn cancel(&self, user: Uuid) -> bool {
        let mut inner = self.inner.lock().unwrap();
        let before = inner.queue.len();
        inner.queue.retain(|w| w.ticket.user_id != user);
        before != inner.queue.len()
    }

    /// Remember that these two just chatted, so they aren't paired again soon.
    pub fn remember_pair(&self, a: Uuid, b: Uuid) {
        self.inner.lock().unwrap().recent.insert(key(a, b), Instant::now());
    }

    pub fn forget_pair(&self, a: Uuid, b: Uuid) {
        self.inner.lock().unwrap().recent.remove(&key(a, b));
    }

    pub fn waiting_count(&self) -> usize {
        let now = Instant::now();
        self.inner.lock().unwrap().queue.iter().filter(|w| now.duration_since(w.last_seen) < TICKET_TTL).count()
    }
}

/// Short presence map: who has used the app in the last few minutes.
#[derive(Default)]
pub struct Presence {
    seen: Mutex<HashMap<Uuid, Instant>>,
}

impl Presence {
    pub fn touch(&self, user: Uuid) {
        self.seen.lock().unwrap().insert(user, Instant::now());
    }
    pub fn remove(&self, user: Uuid) {
        self.seen.lock().unwrap().remove(&user);
    }
    pub fn online(&self) -> usize {
        let now = Instant::now();
        let mut seen = self.seen.lock().unwrap();
        seen.retain(|_, t| now.duration_since(*t) < Duration::from_secs(120));
        seen.len()
    }
}

/// Results waiting to be picked up by the user who was paired while waiting.
pub struct Mailbox<T> {
    items: Mutex<HashMap<Uuid, (T, Instant)>>,
}

impl<T> Default for Mailbox<T> {
    fn default() -> Self {
        Self { items: Mutex::new(HashMap::new()) }
    }
}

impl<T: Clone> Mailbox<T> {
    pub fn put(&self, user: Uuid, item: T) {
        self.items.lock().unwrap().insert(user, (item, Instant::now()));
    }
    pub fn take(&self, user: Uuid) -> Option<T> {
        let mut items = self.items.lock().unwrap();
        items.retain(|_, (_, t)| t.elapsed() < Duration::from_secs(120));
        items.remove(&user).map(|(v, _)| v)
    }
}

/// Time-based cooldown after a skip.
#[derive(Default)]
pub struct Cooldowns {
    until: Mutex<HashMap<Uuid, Instant>>,
}

impl Cooldowns {
    pub fn start(&self, user: Uuid, d: Duration) {
        if d.is_zero() {
            return;
        }
        self.until.lock().unwrap().insert(user, Instant::now() + d);
    }
    /// Seconds left, if still cooling down.
    pub fn remaining(&self, user: Uuid) -> Option<u64> {
        let mut m = self.until.lock().unwrap();
        let now = Instant::now();
        match m.get(&user) {
            Some(t) if *t > now => Some((*t - now).as_secs().max(1)),
            Some(_) => {
                m.remove(&user);
                None
            }
            None => None,
        }
    }
}

/// Recent activity keyed by user, for in-memory rate limits.
#[derive(Default)]
pub struct RateLimiter {
    hits: Mutex<HashMap<String, VecDeque<Instant>>>,
}

impl RateLimiter {
    /// Hits for `key` inside `window`, without adding one.
    pub fn count(&self, key: &str, window: Duration) -> usize {
        let now = Instant::now();
        let hits = self.hits.lock().unwrap();
        hits.get(key).map(|q| q.iter().filter(|t| now.duration_since(**t) <= window).count()).unwrap_or(0)
    }

    /// Allow at most `max` hits per `window` for `key`.
    pub fn check(&self, key: &str, max: usize, window: Duration) -> bool {
        let now = Instant::now();
        let mut hits = self.hits.lock().unwrap();
        if hits.len() > 50_000 {
            // Per-address keys would otherwise grow without end.
            hits.retain(|_, q| q.back().map(|t| now.duration_since(*t) < Duration::from_secs(86_400)).unwrap_or(false));
        }
        let q = hits.entry(key.to_string()).or_default();
        while q.front().map(|t| now.duration_since(*t) > window).unwrap_or(false) {
            q.pop_front();
        }
        if q.len() >= max {
            return false;
        }
        q.push_back(now);
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn t(interests: &[&str]) -> Ticket {
        Ticket {
            user_id: Uuid::new_v4(),
            mode: "text".into(),
            interests: interests.iter().map(|s| s.to_string()).collect(),
            languages: vec!["Hindi".into()],
            ..Default::default()
        }
    }

    #[test]
    fn looking_at_the_queue_doesnt_keep_someone_in_it() {
        let m = Matcher::new();
        let w = t(&["Music"]);
        let id = w.user_id;
        m.join(w);
        assert!(m.is_waiting(id));
        assert!(!m.is_waiting(Uuid::new_v4()));
        // is_waiting must not refresh last_seen the way touch does.
        {
            let mut inner = m.inner.lock().unwrap();
            inner.queue[0].last_seen = Instant::now() - TICKET_TTL - Duration::from_secs(1);
        }
        assert!(!m.is_waiting(id), "a phone that stopped polling isn't waiting");
        assert!(!m.is_waiting(id), "and asking again doesn't bring it back");
    }

    #[test]
    fn first_waits_second_pairs() {
        let m = Matcher::new();
        let a = t(&["Cricket"]);
        let b = t(&["Music"]);
        assert_eq!(m.join(a.clone()), JoinOutcome::Waiting);
        assert_eq!(m.join(b), JoinOutcome::Paired(a.user_id));
        assert_eq!(m.waiting_count(), 0);
    }

    #[test]
    fn prefers_shared_interests() {
        let m = Matcher::new();
        let music = t(&["Music"]);
        let cricket = t(&["Cricket", "Coding"]);
        m.join(music.clone());
        m.join(cricket.clone());
        // cricket paired with music above? No: second join pairs with first waiting.
        let m = Matcher::new();
        m.join(music.clone());
        let other = t(&["Cricket"]);
        m.join(Ticket { mode: "voice".into(), ..other.clone() }); // different mode, waits
        let fan = t(&["Cricket"]);
        let c2 = t(&["Cricket"]);
        let m2 = Matcher::new();
        m2.join(music.clone());
        m2.join(Ticket { user_id: c2.user_id, ..t(&["Cricket"]) });
        // m2 had music waiting, then c2 paired with music. Fresh check:
        let m3 = Matcher::new();
        let w1 = t(&["Music"]);
        let w2 = t(&["Cricket"]);
        m3.join(w1.clone());
        // w1 and w2 can't pair if w2 requires shared interest
        assert_eq!(m3.join(Ticket { require_shared_interest: true, ..w2.clone() }), JoinOutcome::Waiting);
        assert_eq!(m3.join(fan), JoinOutcome::Paired(w2.user_id));
    }

    #[test]
    fn best_score_wins_among_waiting() {
        let m = Matcher::new();
        let a = t(&["Music"]);
        let b = t(&["Cricket", "Coding"]);
        // Make a and b unable to pair with each other.
        let mut a2 = a.clone();
        a2.excluded.insert(b.user_id);
        m.join(a2);
        m.join(b.clone());
        assert_eq!(m.waiting_count(), 2);
        let c = t(&["Cricket", "Coding"]);
        assert_eq!(m.join(c), JoinOutcome::Paired(b.user_id));
    }

    #[test]
    fn blocks_work_both_ways() {
        let m = Matcher::new();
        let a = t(&[]);
        let mut b = t(&[]);
        b.excluded.insert(a.user_id);
        m.join(a.clone());
        assert_eq!(m.join(b), JoinOutcome::Waiting);
    }

    #[test]
    fn recent_pairs_not_rematched() {
        let m = Matcher::new();
        let a = t(&[]);
        let b = t(&[]);
        m.remember_pair(a.user_id, b.user_id);
        m.join(a.clone());
        assert_eq!(m.join(b.clone()), JoinOutcome::Waiting);
        m.forget_pair(a.user_id, b.user_id);
        m.cancel(b.user_id);
        assert_eq!(m.join(b), JoinOutcome::Paired(a.user_id));
    }

    #[test]
    fn filters_region_age_verified() {
        let mut a = t(&[]);
        a.want_region = Some("Maharashtra".into());
        a.want_age = Some((18, 25));
        let mut b = t(&[]);
        b.region = Some("maharashtra".into());
        b.age = Some(22);
        assert!(compatible(&a, &b));
        b.age = Some(30);
        assert!(!compatible(&a, &b));
        b.age = Some(22);
        a.want_verified = true;
        assert!(!compatible(&a, &b));
        b.verified = true;
        assert!(compatible(&a, &b));
        b.mode = "voice".into();
        assert!(!compatible(&a, &b));
    }

    #[test]
    fn boosted_go_first() {
        let m = Matcher::new();
        let plain = t(&["Cricket"]);
        let mut boosted = t(&[]);
        boosted.boosted = true;
        let mut p2 = plain.clone();
        p2.excluded.insert(boosted.user_id);
        m.join(p2);
        m.join(boosted.clone());
        assert_eq!(m.join(t(&["Cricket"])), JoinOutcome::Paired(boosted.user_id));
    }

    #[test]
    fn cancel_and_touch() {
        let m = Matcher::new();
        let a = t(&[]);
        m.join(a.clone());
        assert!(m.touch(a.user_id).is_some());
        assert!(m.cancel(a.user_id));
        assert!(m.touch(a.user_id).is_none());
    }

    #[test]
    fn rate_limiter_and_cooldown() {
        let r = RateLimiter::default();
        assert!(r.check("k", 2, Duration::from_secs(60)));
        assert!(r.check("k", 2, Duration::from_secs(60)));
        assert!(!r.check("k", 2, Duration::from_secs(60)));
        let c = Cooldowns::default();
        let u = Uuid::new_v4();
        c.start(u, Duration::from_secs(3));
        assert!(c.remaining(u).is_some());
    }
}
