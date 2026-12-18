//! Sending one-time sign-in codes by SMS.

use async_trait::async_trait;
use serde_json::json;

#[async_trait]
pub trait OtpSender: Send + Sync {
    /// Code the server should issue for this phone. Real providers get a random code.
    fn make_code(&self) -> String {
        use rand::Rng;
        format!("{:06}", rand::thread_rng().gen_range(0..1_000_000))
    }
    async fn send(&self, phone_e164: &str, code: &str) -> Result<(), String>;
}

/// Local development: no SMS is sent and the code is always the configured dev code.
pub struct DevOtpSender {
    pub code: String,
}

#[async_trait]
impl OtpSender for DevOtpSender {
    fn make_code(&self) -> String {
        self.code.clone()
    }
    async fn send(&self, phone_e164: &str, _code: &str) -> Result<(), String> {
        let masked = format!("{}****{}", &phone_e164[..5], &phone_e164[phone_e164.len() - 2..]);
        tracing::info!(phone = %masked, "dev OTP issued (use DEV_OTP_CODE)");
        Ok(())
    }
}

/// MSG91 OTP over its v5 Flow API. Needs MSG91_AUTH_KEY and a DLT-approved
/// MSG91_TEMPLATE_ID whose body contains the `##otp##` variable.
/// Check the request shape against MSG91's current docs before going live.
pub struct Msg91Sender {
    pub auth_key: String,
    pub template_id: String,
    pub client: reqwest::Client,
}

#[async_trait]
impl OtpSender for Msg91Sender {
    async fn send(&self, phone_e164: &str, code: &str) -> Result<(), String> {
        if self.auth_key.is_empty() || self.template_id.is_empty() {
            return Err("MSG91 is not configured".into());
        }
        let mobile = phone_e164.trim_start_matches('+');
        let res = self
            .client
            .post("https://control.msg91.com/api/v5/flow")
            .header("authkey", &self.auth_key)
            .json(&json!({
                "template_id": self.template_id,
                "short_url": "0",
                "recipients": [{ "mobiles": mobile, "otp": code }]
            }))
            .send()
            .await
            .map_err(|e| e.to_string())?;
        if res.status().is_success() {
            Ok(())
        } else {
            Err(format!("MSG91 returned {}", res.status()))
        }
    }
}
