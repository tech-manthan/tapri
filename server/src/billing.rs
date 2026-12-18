//! Checking Google Play purchases for Plus and coin packs.
//!
//! Real checks need a Google Play service account (Play Developer API). Until one
//! is set up, `DevVerifier` accepts test tokens that start with "test_" outside prod.

use async_trait::async_trait;
use chrono::{DateTime, Duration, Utc};

#[derive(Debug, Clone, PartialEq)]
pub enum Verified {
    Subscription { expires_at: DateTime<Utc> },
    Coins { amount: i32 },
}

#[async_trait]
pub trait PurchaseVerifier: Send + Sync {
    async fn verify(&self, product_id: &str, purchase_token: &str) -> Result<Verified, String>;
}

/// Products the app sells. Prices live in Play Console; these are the ids.
pub fn product_kind(product_id: &str) -> Option<Verified> {
    match product_id {
        "plus_monthly" => Some(Verified::Subscription { expires_at: Utc::now() + Duration::days(30) }),
        "plus_yearly" => Some(Verified::Subscription { expires_at: Utc::now() + Duration::days(365) }),
        "coins_60" => Some(Verified::Coins { amount: 60 }),
        "coins_150" => Some(Verified::Coins { amount: 150 }),
        "coins_400" => Some(Verified::Coins { amount: 400 }),
        _ => None,
    }
}

pub struct DevVerifier {
    pub allow: bool,
}

#[async_trait]
impl PurchaseVerifier for DevVerifier {
    async fn verify(&self, product_id: &str, token: &str) -> Result<Verified, String> {
        if !self.allow {
            return Err("Purchase checking is not set up. Add a Google Play service account.".into());
        }
        if !token.starts_with("test_") {
            return Err("Unknown purchase".into());
        }
        product_kind(product_id).ok_or_else(|| "Unknown product".into())
    }
}
