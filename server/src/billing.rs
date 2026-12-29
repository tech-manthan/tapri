//! Checking Google Play purchases for Plus and coin packs.
//!
//! `GooglePlayVerifier` asks the Play Developer API whether a purchase is real,
//! paid, and made from this Tapri account, then acknowledges it (Play refunds
//! unacknowledged purchases after 3 days) and consumes coin packs so they can
//! be bought again. It needs a Google Play service account. Without one,
//! `DevVerifier` accepts test tokens that start with "test_", outside prod only.

use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};

use async_trait::async_trait;
use chrono::{DateTime, Duration, Utc};
use serde::Deserialize;
use serde_json::Value;
use tokio::sync::Mutex;
use uuid::Uuid;

#[derive(Debug, Clone, PartialEq)]
pub enum Verified {
    Subscription { expires_at: DateTime<Utc> },
    Coins { amount: i32 },
}

#[async_trait]
pub trait PurchaseVerifier: Send + Sync {
    /// `user` is the Tapri account the app says made the purchase. The app passes
    /// [`account_tag`] of it to Play, and a real check refuses a purchase made
    /// under another account.
    async fn verify(&self, user: Uuid, product_id: &str, purchase_token: &str) -> Result<Verified, String>;

    /// Purchase tokens Google says were refunded, charged back or cancelled
    /// since `since_ms` (Unix milliseconds, at most 30 days back).
    async fn voided(&self, _since_ms: i64) -> Result<Vec<String>, String> {
        Ok(vec![])
    }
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

/// What the app passes to Play as the obfuscated account id: the account's id
/// without dashes. Not personal data.
pub fn account_tag(user: Uuid) -> String {
    user.simple().to_string()
}

pub struct DevVerifier {
    pub allow: bool,
}

#[async_trait]
impl PurchaseVerifier for DevVerifier {
    async fn verify(&self, _user: Uuid, product_id: &str, token: &str) -> Result<Verified, String> {
        if !self.allow {
            return Err("Purchase checking is not set up. Add a Google Play service account.".into());
        }
        if !token.starts_with("test_") {
            return Err("Unknown purchase".into());
        }
        product_kind(product_id).ok_or_else(|| "Unknown product".into())
    }
}

/// Gives an OAuth access token for the Play Developer API.
#[async_trait]
pub trait TokenSource: Send + Sync {
    async fn token(&self) -> Result<String, String>;
}

/// A fixed token, for tests against a fake Play API.
pub struct StaticToken(pub String);

#[async_trait]
impl TokenSource for StaticToken {
    async fn token(&self) -> Result<String, String> {
        Ok(self.0.clone())
    }
}

#[derive(Deserialize)]
pub struct ServiceAccountKey {
    pub client_email: String,
    pub private_key: String,
    #[serde(default = "default_token_uri")]
    pub token_uri: String,
}

fn default_token_uri() -> String {
    "https://oauth2.googleapis.com/token".into()
}

/// Signs a JWT with the service account's key and swaps it for an access token,
/// cached until shortly before it expires.
pub struct ServiceAccountTokens {
    key: ServiceAccountKey,
    signing: jsonwebtoken::EncodingKey,
    client: reqwest::Client,
    cache: Mutex<Option<(String, u64)>>,
}

impl ServiceAccountTokens {
    pub fn from_json(json: &str, client: reqwest::Client) -> Result<Self, String> {
        let key: ServiceAccountKey = serde_json::from_str(json).map_err(|e| format!("service account JSON: {e}"))?;
        let signing = jsonwebtoken::EncodingKey::from_rsa_pem(key.private_key.as_bytes()).map_err(|e| format!("service account key: {e}"))?;
        Ok(Self { key, signing, client, cache: Mutex::new(None) })
    }

    pub fn assertion(&self, now: u64) -> Result<String, String> {
        let claims = serde_json::json!({
            "iss": self.key.client_email,
            "scope": "https://www.googleapis.com/auth/androidpublisher",
            "aud": self.key.token_uri,
            "iat": now,
            "exp": now + 3600,
        });
        jsonwebtoken::encode(&jsonwebtoken::Header::new(jsonwebtoken::Algorithm::RS256), &claims, &self.signing).map_err(|e| e.to_string())
    }
}

fn now_secs() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

#[async_trait]
impl TokenSource for ServiceAccountTokens {
    async fn token(&self) -> Result<String, String> {
        let now = now_secs();
        let mut cache = self.cache.lock().await;
        if let Some((t, exp)) = cache.as_ref() {
            if *exp > now + 60 {
                return Ok(t.clone());
            }
        }
        let res = self
            .client
            .post(&self.key.token_uri)
            .form(&[("grant_type", "urn:ietf:params:oauth:grant-type:jwt-bearer"), ("assertion", &self.assertion(now)?)])
            .send()
            .await
            .map_err(|e| format!("token request: {e}"))?;
        if !res.status().is_success() {
            return Err(format!("token request: HTTP {}", res.status()));
        }
        let v: Value = res.json().await.map_err(|e| e.to_string())?;
        let t = v["access_token"].as_str().ok_or("no access_token")?.to_string();
        let exp = now + v["expires_in"].as_u64().unwrap_or(3600);
        *cache = Some((t.clone(), exp));
        Ok(t)
    }
}

pub struct GooglePlayVerifier {
    pub package: String,
    /// https://androidpublisher.googleapis.com in production.
    pub base_url: String,
    pub tokens: Arc<dyn TokenSource>,
    pub client: reqwest::Client,
}

impl GooglePlayVerifier {
    fn url(&self, rest: &str) -> String {
        format!("{}/androidpublisher/v3/applications/{}/purchases/{rest}", self.base_url.trim_end_matches('/'), self.package)
    }

    async fn get(&self, rest: &str) -> Result<Value, String> {
        let t = self.tokens.token().await?;
        let res = self.client.get(self.url(rest)).bearer_auth(t).send().await.map_err(|e| e.to_string())?;
        match res.status().as_u16() {
            200 => res.json().await.map_err(|e| e.to_string()),
            400 | 404 | 410 => Err("Google Play doesn't know this purchase.".into()),
            s => Err(format!("Google Play check failed (HTTP {s}). Try again.")),
        }
    }

    async fn post(&self, rest: &str) -> Result<(), String> {
        let t = self.tokens.token().await?;
        let res = self.client.post(self.url(rest)).bearer_auth(t).json(&serde_json::json!({})).send().await.map_err(|e| e.to_string())?;
        if res.status().is_success() {
            Ok(())
        } else {
            Err(format!("Google Play acknowledge failed (HTTP {})", res.status()))
        }
    }
}

/// Purchase tokens are opaque; keep them to URL-safe characters before they go
/// into a path.
fn safe_segment(s: &str) -> bool {
    !s.is_empty()
        && s.len() <= 512
        && !s.contains("..")
        && s.bytes().all(|b| b.is_ascii_alphanumeric() || b"-_.".contains(&b))
}

#[async_trait]
impl PurchaseVerifier for GooglePlayVerifier {
    async fn verify(&self, user: Uuid, product_id: &str, token: &str) -> Result<Verified, String> {
        let kind = product_kind(product_id).ok_or("Unknown product")?;
        if !safe_segment(token) {
            return Err("Unknown purchase".into());
        }
        let tag = account_tag(user);
        match kind {
            Verified::Subscription { .. } => {
                let v = self.get(&format!("subscriptionsv2/tokens/{token}")).await?;
                if v["externalAccountIdentifiers"]["obfuscatedExternalAccountId"].as_str() != Some(tag.as_str()) {
                    return Err("This purchase belongs to another account.".into());
                }
                let state = v["subscriptionState"].as_str().unwrap_or("");
                if !matches!(state, "SUBSCRIPTION_STATE_ACTIVE" | "SUBSCRIPTION_STATE_IN_GRACE_PERIOD") {
                    return Err("This subscription isn't active.".into());
                }
                let line = v["lineItems"]
                    .as_array()
                    .and_then(|items| items.iter().find(|i| i["productId"].as_str() == Some(product_id)))
                    .ok_or("This purchase is for another product.")?;
                let expires_at = line["expiryTime"]
                    .as_str()
                    .and_then(|s| DateTime::parse_from_rfc3339(s).ok())
                    .map(|d| d.with_timezone(&Utc))
                    .ok_or("Google Play gave no end date.")?;
                if expires_at <= Utc::now() {
                    return Err("This subscription has ended.".into());
                }
                if v["acknowledgementState"].as_str() == Some("ACKNOWLEDGEMENT_STATE_PENDING") {
                    self.post(&format!("subscriptions/{product_id}/tokens/{token}:acknowledge")).await?;
                }
                Ok(Verified::Subscription { expires_at })
            }
            Verified::Coins { amount } => {
                let v = self.get(&format!("products/{product_id}/tokens/{token}")).await?;
                if v["obfuscatedExternalAccountId"].as_str() != Some(tag.as_str()) {
                    return Err("This purchase belongs to another account.".into());
                }
                // 0 = purchased, 1 = cancelled, 2 = pending payment.
                if v["purchaseState"].as_i64() != Some(0) {
                    return Err("This purchase isn't paid yet.".into());
                }
                // 1 = already consumed: it was granted before.
                if v["consumptionState"].as_i64() == Some(1) {
                    return Err("This purchase was already added.".into());
                }
                let qty = v["quantity"].as_i64().unwrap_or(1).clamp(1, 10) as i32;
                self.post(&format!("products/{product_id}/tokens/{token}:consume")).await?;
                Ok(Verified::Coins { amount: amount * qty })
            }
        }
    }

    async fn voided(&self, since_ms: i64) -> Result<Vec<String>, String> {
        // type=1 lists voided subscriptions as well as one-time products.
        let mut out = Vec::new();
        let mut page: Option<String> = None;
        for _ in 0..20 {
            let mut rest = format!("voidedpurchases?type=1&maxResults=1000&startTime={since_ms}");
            if let Some(p) = &page {
                if !safe_segment(p) {
                    break;
                }
                rest.push_str(&format!("&token={p}"));
            }
            let v = self.get(&rest).await?;
            for item in v["voidedPurchases"].as_array().into_iter().flatten() {
                if let Some(t) = item["purchaseToken"].as_str() {
                    out.push(t.to_string());
                }
            }
            page = v["tokenPagination"]["nextPageToken"].as_str().map(String::from);
            if page.is_none() {
                break;
            }
        }
        Ok(out)
    }
}

/// Take back what refunded or charged-back purchases gave: Plus ends now and
/// the coins come off the balance (never below zero). Each purchase once.
/// Returns how many purchases were taken back.
pub async fn take_back_voided(db: &sqlx::PgPool, verifier: &dyn PurchaseVerifier) -> Result<usize, String> {
    let since = (Utc::now() - Duration::days(30)).timestamp_millis();
    let tokens = verifier.voided(since).await?;
    let mut n = 0;
    for token in tokens {
        let mut tx = db.begin().await.map_err(|e| e.to_string())?;
        let row: Option<(Uuid, String, Option<i32>)> = sqlx::query_as(
            "UPDATE purchases SET voided_at = now() WHERE purchase_token = $1 AND voided_at IS NULL RETURNING user_id, product_id, granted_coins",
        )
        .bind(&token)
        .fetch_optional(&mut *tx)
        .await
        .map_err(|e| e.to_string())?;
        let Some((user, product, coins)) = row else { continue };
        match product_kind(&product) {
            Some(Verified::Subscription { .. }) => {
                sqlx::query("UPDATE users SET plus_until = LEAST(plus_until, now()) WHERE id = $1")
                    .bind(user)
                    .execute(&mut *tx)
                    .await
                    .map_err(|e| e.to_string())?;
            }
            Some(Verified::Coins { amount }) => {
                let take = coins.unwrap_or(amount);
                let before: (i32,) = sqlx::query_as("SELECT coins FROM users WHERE id = $1 FOR UPDATE")
                    .bind(user)
                    .fetch_one(&mut *tx)
                    .await
                    .map_err(|e| e.to_string())?;
                let taken = take.min(before.0);
                sqlx::query("UPDATE users SET coins = coins - $2 WHERE id = $1").bind(user).bind(taken).execute(&mut *tx).await.map_err(|e| e.to_string())?;
                sqlx::query("INSERT INTO coin_ledger (id, user_id, delta, reason, ref) VALUES ($1, $2, $3, 'refund', $4)")
                    .bind(Uuid::new_v4())
                    .bind(user)
                    .bind(-taken)
                    .bind(&product)
                    .execute(&mut *tx)
                    .await
                    .map_err(|e| e.to_string())?;
                if taken < take {
                    tracing::warn!(%user, spent = take - taken, "refunded coins were already spent");
                }
                // Coins from a refunded purchase may have gone to a creator as
                // tips: those tips must never be paid out without a look.
                sqlx::query("UPDATE tips SET disputed = TRUE WHERE from_user = $1 AND created_at > now() - interval '120 days'")
                    .bind(user)
                    .execute(&mut *tx)
                    .await
                    .map_err(|e| e.to_string())?;
            }
            None => {}
        }
        tx.commit().await.map_err(|e| e.to_string())?;
        n += 1;
    }
    Ok(n)
}

/// Checks Google for refunds every hour.
pub fn spawn_refund_sweep(db: sqlx::PgPool, verifier: Arc<dyn PurchaseVerifier>) {
    tokio::spawn(async move {
        let mut tick = tokio::time::interval(std::time::Duration::from_secs(3600));
        loop {
            tick.tick().await;
            match take_back_voided(&db, verifier.as_ref()).await {
                Ok(0) => {}
                Ok(n) => tracing::info!(n, "took back refunded purchases"),
                Err(e) => tracing::warn!(error = %e, "refund check failed"),
            }
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn segments() {
        assert!(safe_segment("abc.DEF-123_x"));
        assert!(!safe_segment("../../x"));
        assert!(!safe_segment("a/b"));
        assert!(!safe_segment(".."));
        assert!(!safe_segment("abc..def"));
        assert!(!safe_segment("a?b"));
        assert!(!safe_segment(""));
    }

    #[test]
    fn tags_are_stable() {
        let u = Uuid::parse_str("35eced6e-21b9-4fe8-bc54-0fe25b75a6bd").unwrap();
        assert_eq!(account_tag(u), "35eced6e21b94fe8bc540fe25b75a6bd");
    }
}
