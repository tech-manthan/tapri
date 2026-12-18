//! AdMob server-side verification (SSV) for rewarded ads.
//!
//! When someone finishes a rewarded ad, Google calls our callback URL with the
//! reward details and an ECDSA P-256 signature. Only a callback that Google
//! signed grants skips, so the app can't grant itself rewards. See
//! https://developers.google.com/admob/android/ssv

use std::collections::HashMap;
use std::sync::Mutex;

use async_trait::async_trait;
use base64::Engine;
use p256::ecdsa::signature::Verifier;
use p256::ecdsa::{DerSignature, VerifyingKey};
use p256::pkcs8::DecodePublicKey;

/// Where Google publishes the keys that sign SSV callbacks.
pub const GOOGLE_KEYS_URL: &str = "https://www.gstatic.com/admob/reward/verifier-keys.json";

#[async_trait]
pub trait SsvKeys: Send + Sync {
    async fn key(&self, key_id: &str) -> Result<VerifyingKey, String>;
}

/// Parse Google's key file: `{"keys":[{"keyId":123,"pem":"-----BEGIN PUBLIC KEY-----...","base64":"..."}]}`.
pub fn parse_keys(json: &serde_json::Value) -> HashMap<String, VerifyingKey> {
    let mut out = HashMap::new();
    for k in json["keys"].as_array().into_iter().flatten() {
        let id = match &k["keyId"] {
            serde_json::Value::Number(n) => n.to_string(),
            serde_json::Value::String(s) => s.clone(),
            _ => continue,
        };
        if let Some(key) = k["pem"].as_str().and_then(|p| VerifyingKey::from_public_key_pem(p).ok()) {
            out.insert(id, key);
        }
    }
    out
}

/// Fetches Google's keys and keeps them; fetches again for a key id it hasn't seen.
pub struct GoogleSsvKeys {
    pub url: String,
    pub client: reqwest::Client,
    pub cache: Mutex<HashMap<String, VerifyingKey>>,
}

#[async_trait]
impl SsvKeys for GoogleSsvKeys {
    async fn key(&self, key_id: &str) -> Result<VerifyingKey, String> {
        if let Some(k) = self.cache.lock().unwrap().get(key_id) {
            return Ok(*k);
        }
        let v: serde_json::Value = self.client.get(&self.url).send().await.map_err(|e| e.to_string())?.json().await.map_err(|e| e.to_string())?;
        let keys = parse_keys(&v);
        let found = keys.get(key_id).copied();
        *self.cache.lock().unwrap() = keys;
        found.ok_or_else(|| "unknown SSV key id".into())
    }
}

/// Fixed keys, for tests.
pub struct StaticSsvKeys(pub HashMap<String, VerifyingKey>);

#[async_trait]
impl SsvKeys for StaticSsvKeys {
    async fn key(&self, key_id: &str) -> Result<VerifyingKey, String> {
        self.0.get(key_id).copied().ok_or_else(|| "unknown SSV key id".into())
    }
}

/// A checked callback.
#[derive(Debug, PartialEq)]
pub struct Reward {
    pub transaction_id: String,
    pub user_id: String,
}

/// Check one callback's raw query string. Google signs every byte before
/// `&signature=`, and puts `signature` and `key_id` last.
pub async fn verify(keys: &dyn SsvKeys, raw_query: &str) -> Result<Reward, String> {
    let at = raw_query.find("&signature=").ok_or("no signature")?;
    let (message, tail) = raw_query.split_at(at);
    let mut sig = None;
    let mut key_id = None;
    for pair in tail.trim_start_matches('&').split('&') {
        match pair.split_once('=') {
            Some(("signature", v)) => sig = Some(v),
            Some(("key_id", v)) => key_id = Some(v),
            _ => {}
        }
    }
    let sig = sig.ok_or("no signature")?;
    let key_id = key_id.ok_or("no key id")?;
    let der = base64::engine::general_purpose::URL_SAFE_NO_PAD
        .decode(sig.trim_end_matches('='))
        .map_err(|_| "bad signature encoding")?;
    let sig = DerSignature::try_from(der.as_slice()).map_err(|_| "bad signature")?;
    let key = keys.key(key_id).await?;
    key.verify(message.as_bytes(), &sig).map_err(|_| "signature doesn't match")?;

    let mut transaction_id = None;
    let mut user_id = None;
    for pair in message.split('&') {
        match pair.split_once('=') {
            Some(("transaction_id", v)) => transaction_id = Some(v.to_string()),
            Some(("user_id", v)) => user_id = Some(v.to_string()),
            _ => {}
        }
    }
    Ok(Reward {
        transaction_id: transaction_id.filter(|t| !t.is_empty() && t.len() <= 128).ok_or("no transaction id")?,
        user_id: user_id.filter(|u| !u.is_empty()).ok_or("no user id")?,
    })
}

#[cfg(test)]
pub mod tests {
    use super::*;
    use p256::ecdsa::signature::Signer;
    use p256::ecdsa::SigningKey;

    /// Signs a query string the way Google does. Shared with the API tests.
    pub fn sign(key: &SigningKey, message: &str, key_id: &str) -> String {
        let sig: p256::ecdsa::Signature = key.sign(message.as_bytes());
        let b64 = base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(sig.to_der().as_bytes());
        format!("{message}&signature={b64}&key_id={key_id}")
    }

    fn setup() -> (SigningKey, StaticSsvKeys) {
        let sk = SigningKey::from_slice(&[7u8; 32]).unwrap();
        let mut m = HashMap::new();
        m.insert("3335741209".to_string(), *sk.verifying_key());
        (sk, StaticSsvKeys(m))
    }

    #[tokio::test]
    async fn accepts_googles_signature_and_rejects_changes() {
        let (sk, keys) = setup();
        let msg = "ad_network=5450213213286189855&ad_unit=1234&reward_amount=5&reward_item=skips&timestamp=1507770365237823&transaction_id=18fa792de1bca816048293fc71035638&user_id=abc";
        let q = sign(&sk, msg, "3335741209");
        let r = verify(&keys, &q).await.unwrap();
        assert_eq!(r, Reward { transaction_id: "18fa792de1bca816048293fc71035638".into(), user_id: "abc".into() });

        // Someone changes the user id after signing.
        let tampered = q.replace("user_id=abc", "user_id=xyz");
        assert!(verify(&keys, &tampered).await.is_err());
        // Unknown key id, missing signature, junk signature.
        assert!(verify(&keys, &q.replace("key_id=3335741209", "key_id=1")).await.is_err());
        assert!(verify(&keys, msg).await.is_err());
        assert!(verify(&keys, &format!("{msg}&signature=AAAA&key_id=3335741209")).await.is_err());
        // A key from somebody else.
        let other = SigningKey::from_slice(&[9u8; 32]).unwrap();
        assert!(verify(&keys, &sign(&other, msg, "3335741209")).await.is_err());
    }

    #[test]
    fn reads_googles_key_file() {
        let (sk, _) = setup();
        use p256::pkcs8::EncodePublicKey;
        let pem = sk.verifying_key().to_public_key_pem(p256::pkcs8::LineEnding::LF).unwrap();
        let v = serde_json::json!({"keys": [{"keyId": 3335741209u64, "pem": pem, "base64": "x"}]});
        let keys = parse_keys(&v);
        assert_eq!(keys.get("3335741209"), Some(sk.verifying_key()));
    }
}
