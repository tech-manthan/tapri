//! Server-side feature flags, stored in Postgres and cached in memory.

use std::sync::RwLock;
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use serde_json::Value;
use sha2::{Digest, Sha256};
use sqlx::PgPool;
use uuid::Uuid;

#[derive(Debug, Clone, Serialize, Deserialize, sqlx::FromRow)]
pub struct Flag {
    pub key: String,
    pub description: String,
    pub enabled: bool,
    pub tier: String,
    pub rollout_percent: i32,
    pub regions: Vec<String>,
    pub allow_users: Vec<Uuid>,
    pub requires_verified: bool,
    pub min_karma: i32,
    pub config: Value,
    pub phase: i32,
}

/// What the app needs to know about one flag for one user.
#[derive(Debug, Clone, Serialize, PartialEq)]
pub struct FlagView {
    /// The feature is switched on for this user's group, so the app shows it.
    pub on: bool,
    /// Shown but locked: the user needs Plus, coins, verification or more karma.
    pub locked: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub locked_reason: Option<&'static str>,
    pub tier: String,
    pub config: Value,
}

/// The parts of a user that flags look at.
#[derive(Debug, Clone, Default)]
pub struct FlagSubject {
    pub user_id: Uuid,
    pub is_plus: bool,
    pub verified: bool,
    pub karma: i32,
    pub region: Option<String>,
    /// Has an open report against them.
    pub recently_reported: bool,
}

/// Stable 0..99 bucket per user and flag, so rollouts don't flicker.
pub fn bucket(user: Uuid, key: &str) -> i32 {
    let mut h = Sha256::new();
    h.update(user.as_bytes());
    h.update(key.as_bytes());
    let d = h.finalize();
    (u16::from_be_bytes([d[0], d[1]]) % 100) as i32
}

pub fn evaluate(flag: &Flag, s: &FlagSubject) -> FlagView {
    let allowed = flag.allow_users.contains(&s.user_id);
    let region_ok = flag.regions.is_empty()
        || s.region.as_deref().map(|r| flag.regions.iter().any(|x| x.eq_ignore_ascii_case(r))).unwrap_or(false);
    let rollout_ok = bucket(s.user_id, &flag.key) < flag.rollout_percent;
    let on = flag.enabled && flag.tier != "internal" && (allowed || (region_ok && rollout_ok));

    // Safety rule from the plan: risky features stay locked for unverified,
    // recently reported or low-karma users.
    let locked_reason = if !on {
        None
    } else if flag.requires_verified && !s.verified {
        Some("verify")
    } else if flag.requires_verified && s.recently_reported {
        Some("under_review")
    } else if s.karma < flag.min_karma {
        Some("karma")
    } else if flag.tier == "plus" && !s.is_plus {
        Some("plus")
    } else {
        None
    };
    FlagView {
        on,
        locked: locked_reason.is_some(),
        locked_reason,
        tier: flag.tier.clone(),
        config: flag.config.clone(),
    }
}

/// In-memory copy of the flags table, refreshed every few seconds or on admin change.
pub struct FlagCache {
    flags: RwLock<(Vec<Flag>, Instant)>,
    ttl: Duration,
}

impl FlagCache {
    pub fn new() -> Self {
        Self { flags: RwLock::new((Vec::new(), Instant::now() - Duration::from_secs(3600))), ttl: Duration::from_secs(5) }
    }

    pub async fn all(&self, db: &PgPool) -> Result<Vec<Flag>, sqlx::Error> {
        {
            let g = self.flags.read().unwrap();
            if g.1.elapsed() < self.ttl && !g.0.is_empty() {
                return Ok(g.0.clone());
            }
        }
        let rows: Vec<Flag> = sqlx::query_as(
            "SELECT key, description, enabled, tier, rollout_percent, regions, allow_users, requires_verified, min_karma, config, phase
             FROM feature_flags ORDER BY phase, key",
        )
        .fetch_all(db)
        .await?;
        *self.flags.write().unwrap() = (rows.clone(), Instant::now());
        Ok(rows)
    }

    pub fn invalidate(&self) {
        self.flags.write().unwrap().1 = Instant::now() - Duration::from_secs(3600);
    }

    pub async fn get(&self, db: &PgPool, key: &str) -> Result<Option<Flag>, sqlx::Error> {
        Ok(self.all(db).await?.into_iter().find(|f| f.key == key))
    }

    /// Evaluate one flag; a missing flag is off.
    pub async fn view(&self, db: &PgPool, key: &str, s: &FlagSubject) -> Result<FlagView, sqlx::Error> {
        Ok(match self.get(db, key).await? {
            Some(f) => evaluate(&f, s),
            None => FlagView { on: false, locked: false, locked_reason: None, tier: "free".into(), config: Value::Null },
        })
    }

    /// Usable right now: on and not locked.
    pub async fn usable(&self, db: &PgPool, key: &str, s: &FlagSubject) -> Result<bool, sqlx::Error> {
        let v = self.view(db, key, s).await?;
        Ok(v.on && !v.locked)
    }
}

impl Default for FlagCache {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn flag(tier: &str) -> Flag {
        Flag {
            key: "x".into(),
            description: String::new(),
            enabled: true,
            tier: tier.into(),
            rollout_percent: 100,
            regions: vec![],
            allow_users: vec![],
            requires_verified: false,
            min_karma: 0,
            config: json!({}),
            phase: 2,
        }
    }

    fn subj() -> FlagSubject {
        FlagSubject { user_id: Uuid::new_v4(), karma: 100, ..Default::default() }
    }

    #[test]
    fn off_flag_is_off() {
        let mut f = flag("free");
        f.enabled = false;
        assert!(!evaluate(&f, &subj()).on);
    }

    #[test]
    fn plus_feature_locked_for_free_users() {
        let f = flag("plus");
        let v = evaluate(&f, &subj());
        assert!(v.on && v.locked);
        assert_eq!(v.locked_reason, Some("plus"));
        let mut s = subj();
        s.is_plus = true;
        assert!(!evaluate(&f, &s).locked);
    }

    #[test]
    fn rollout_and_allow_list() {
        let mut f = flag("free");
        f.rollout_percent = 0;
        let s = subj();
        assert!(!evaluate(&f, &s).on);
        f.allow_users = vec![s.user_id];
        assert!(evaluate(&f, &s).on);
        // About half of users land in a 50% rollout.
        f.allow_users.clear();
        f.rollout_percent = 50;
        let on = (0..1000).filter(|_| evaluate(&f, &subj()).on).count();
        assert!((400..600).contains(&on), "{on}");
    }

    #[test]
    fn regions() {
        let mut f = flag("free");
        f.regions = vec!["Maharashtra".into()];
        let mut s = subj();
        assert!(!evaluate(&f, &s).on);
        s.region = Some("maharashtra".into());
        assert!(evaluate(&f, &s).on);
    }

    #[test]
    fn safety_locks() {
        let mut f = flag("free");
        f.requires_verified = true;
        f.min_karma = 70;
        let mut s = subj();
        assert_eq!(evaluate(&f, &s).locked_reason, Some("verify"));
        s.verified = true;
        s.recently_reported = true;
        assert_eq!(evaluate(&f, &s).locked_reason, Some("under_review"));
        s.recently_reported = false;
        s.karma = 50;
        assert_eq!(evaluate(&f, &s).locked_reason, Some("karma"));
        s.karma = 90;
        assert!(!evaluate(&f, &s).locked);
    }

    #[test]
    fn internal_flags_never_reach_the_app() {
        assert!(!evaluate(&flag("internal"), &subj()).on);
    }
}
