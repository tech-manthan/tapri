//! Runtime configuration, read from environment variables.
//!
//! In `APP_ENV=dev` (the default) every secret has a clearly fake placeholder so
//! the server runs locally. In `APP_ENV=prod` the server refuses to start while
//! any secret is still a placeholder.

use std::env;

#[derive(Clone, Debug)]
pub struct Config {
    pub env: String,
    pub bind_addr: String,
    pub database_url: String,
    /// Secret for signing app session tokens.
    pub jwt_secret: String,
    /// Pepper for hashing phone numbers (lookup and bans).
    pub phone_pepper: String,
    /// 32-byte key, hex encoded, for encrypting phone numbers and dates of birth.
    pub data_key_hex: String,
    /// Bearer token for the admin API and dashboard.
    pub admin_token: String,
    /// WebSocket URL the phones use to reach LiveKit, e.g. wss://rtc.example.com
    pub livekit_ws_url: String,
    /// HTTP URL the server uses for LiveKit's room service, e.g. http://livekit:7880
    pub livekit_http_url: String,
    pub livekit_api_key: String,
    pub livekit_api_secret: String,
    /// "dev" logs codes and accepts `dev_otp_code`; "msg91" sends real SMS.
    pub otp_provider: String,
    pub dev_otp_code: String,
    pub msg91_auth_key: String,
    pub msg91_template_id: String,
    /// Free skips per day for free users.
    pub free_skips_per_day: i32,
    /// Seconds a user must wait after skipping before matching again.
    pub skip_cooldown_secs: u64,
    /// Most accounts one device may create.
    pub max_accounts_per_device: i64,
    /// Version of the community rules the app must show and the user must accept.
    pub rules_version: i32,
    /// Allowed CORS origin for the admin dashboard when served elsewhere ("*" in dev).
    pub cors_origin: String,
    /// Read the client address from the last X-Forwarded-For entry. Set this only
    /// when the server sits behind a proxy you run (Caddy in deploy/), which
    /// appends the address it saw; otherwise anyone could pick their own address.
    pub trust_proxy: bool,
    /// Most OTP SMS the whole server sends per minute (protects the SMS bill).
    pub otp_global_per_min: usize,
    /// When true, rewarded skips are only granted by AdMob's server-side
    /// verification callback, never by the app's own claim.
    pub rewarded_ssv_required: bool,
    /// Most OTP SMS the whole server sends in 24 hours.
    pub otp_global_per_day: usize,
    /// The rewarded ad unit whose AdMob callbacks we accept (the number after
    /// the slash in ca-app-pub-.../1234567890). Callbacks for any other ad unit,
    /// such as one in someone else's app, are refused.
    pub admob_ssv_ad_unit: String,
}

pub const PLACEHOLDER: &str = "CHANGE_ME";

fn var(name: &str, default: &str) -> String {
    env::var(name).unwrap_or_else(|_| default.to_string())
}

impl Config {
    pub fn from_env() -> Self {
        let cfg = Config {
            env: var("APP_ENV", "dev"),
            bind_addr: var("BIND_ADDR", "0.0.0.0:8080"),
            database_url: var("DATABASE_URL", "postgres://chat@127.0.0.1:5432/chatapp"),
            jwt_secret: var("JWT_SECRET", "dev-jwt-secret-CHANGE_ME"),
            phone_pepper: var("PHONE_PEPPER", "dev-pepper-CHANGE_ME"),
            data_key_hex: var(
                "DATA_KEY_HEX",
                "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f",
            ),
            admin_token: var("ADMIN_TOKEN", "dev-admin-token-CHANGE_ME"),
            livekit_ws_url: var("LIVEKIT_WS_URL", "ws://localhost:7880"),
            livekit_http_url: var("LIVEKIT_HTTP_URL", "http://localhost:7880"),
            livekit_api_key: var("LIVEKIT_API_KEY", "devkey"),
            livekit_api_secret: var("LIVEKIT_API_SECRET", "secret-for-local-dev-only-CHANGE_ME"),
            otp_provider: var("OTP_PROVIDER", "dev"),
            dev_otp_code: var("DEV_OTP_CODE", "123456"),
            msg91_auth_key: var("MSG91_AUTH_KEY", ""),
            msg91_template_id: var("MSG91_TEMPLATE_ID", ""),
            free_skips_per_day: var("FREE_SKIPS_PER_DAY", "20").parse().unwrap_or(20),
            skip_cooldown_secs: var("SKIP_COOLDOWN_SECS", "3").parse().unwrap_or(3),
            max_accounts_per_device: var("MAX_ACCOUNTS_PER_DEVICE", "3").parse().unwrap_or(3),
            rules_version: var("RULES_VERSION", "1").parse().unwrap_or(1),
            cors_origin: var("CORS_ORIGIN", "*"),
            trust_proxy: var("TRUST_PROXY", "false") == "true",
            otp_global_per_min: var("OTP_GLOBAL_PER_MIN", "60").parse().unwrap_or(60),
            rewarded_ssv_required: var("REWARDED_SSV_REQUIRED", "false") == "true",
            otp_global_per_day: var("OTP_GLOBAL_PER_DAY", "20000").parse().unwrap_or(20000),
            admob_ssv_ad_unit: var("ADMOB_SSV_AD_UNIT", ""),
        };
        cfg.check_modes();
        if cfg.is_prod() {
            cfg.assert_prod_ready();
        }
        cfg
    }

    pub fn is_prod(&self) -> bool {
        self.env == "prod"
    }

    /// A typo like APP_ENV=production must not quietly run in dev mode, where
    /// every sign-in code is the fixed dev code.
    pub fn check_modes(&self) {
        if !["dev", "test", "prod"].contains(&self.env.as_str()) {
            panic!("APP_ENV must be dev, test or prod (got {:?})", self.env);
        }
        if !["dev", "msg91"].contains(&self.otp_provider.as_str()) {
            panic!("OTP_PROVIDER must be dev or msg91 (got {:?})", self.otp_provider);
        }
    }

    /// Test-only shortcuts (fake purchase tokens and the like) work only here.
    pub fn allows_dev_shortcuts(&self) -> bool {
        self.env == "dev" || self.env == "test"
    }

    /// Refuse to run in production with placeholder secrets or the dev OTP code.
    pub fn assert_prod_ready(&self) {
        if !self.is_prod() {
            return;
        }
        let secrets = [
            ("JWT_SECRET", &self.jwt_secret),
            ("PHONE_PEPPER", &self.phone_pepper),
            ("ADMIN_TOKEN", &self.admin_token),
            ("LIVEKIT_API_SECRET", &self.livekit_api_secret),
        ];
        for (name, value) in secrets {
            if value.contains(PLACEHOLDER) || value.len() < 24 {
                panic!("{name} must be set to a real secret (24+ chars) when APP_ENV=prod");
            }
        }
        if self.data_key_hex.starts_with("000102") {
            panic!("DATA_KEY_HEX must be set to a random 32-byte hex key when APP_ENV=prod");
        }
        if self.otp_provider == "dev" {
            panic!("OTP_PROVIDER=dev is not allowed when APP_ENV=prod");
        }
        if self.msg91_auth_key.is_empty() || self.msg91_template_id.is_empty() {
            panic!("MSG91_AUTH_KEY and MSG91_TEMPLATE_ID must be set when APP_ENV=prod");
        }
        if self.livekit_api_key == "devkey" {
            panic!("LIVEKIT_API_KEY must be set to your own key when APP_ENV=prod");
        }
        // One leaked secret mustn't unlock two systems.
        let all = [&self.jwt_secret, &self.phone_pepper, &self.admin_token, &self.livekit_api_secret];
        for (i, a) in all.iter().enumerate() {
            if all[i + 1..].contains(a) {
                panic!("JWT_SECRET, PHONE_PEPPER, ADMIN_TOKEN and LIVEKIT_API_SECRET must all be different");
            }
        }
        if self.rewarded_ssv_required && self.admob_ssv_ad_unit.is_empty() {
            panic!("ADMOB_SSV_AD_UNIT must be set when REWARDED_SSV_REQUIRED=true");
        }
    }

    /// Settings used by tests.
    pub fn for_tests(database_url: &str) -> Self {
        let mut c = Config::from_env();
        c.env = "test".into();
        c.database_url = database_url.into();
        c.otp_provider = "dev".into();
        c.dev_otp_code = "123456".into();
        c.admin_token = "test-admin-token".into();
        c.skip_cooldown_secs = 0;
        c.free_skips_per_day = 20;
        c.trust_proxy = true;
        c.otp_global_per_min = 2000;
        c.rewarded_ssv_required = false;
        c.otp_global_per_day = 100_000;
        c.admob_ssv_ad_unit = "5224354917".into();
        c
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    #[should_panic(expected = "APP_ENV must be")]
    fn a_misspelt_app_env_refuses_to_start() {
        let mut c = Config::for_tests("x");
        c.env = "production".into();
        c.check_modes();
    }

    #[test]
    #[should_panic(expected = "MSG91_AUTH_KEY")]
    fn prod_needs_the_sms_keys() {
        let mut c = Config::for_tests("x");
        c.env = "prod".into();
        c.jwt_secret = "a".repeat(32);
        c.phone_pepper = "b".repeat(32);
        c.admin_token = "c".repeat(32);
        c.livekit_api_secret = "d".repeat(32);
        c.data_key_hex = "ab".repeat(32);
        c.otp_provider = "msg91".into();
        c.assert_prod_ready();
    }

    #[test]
    #[should_panic(expected = "must all be different")]
    fn prod_refuses_one_secret_for_two_jobs() {
        let mut c = Config::for_tests("x");
        c.env = "prod".into();
        c.jwt_secret = "a".repeat(32);
        c.phone_pepper = "b".repeat(32);
        c.admin_token = "c".repeat(32);
        c.livekit_api_secret = "a".repeat(32);
        c.data_key_hex = "ab".repeat(32);
        c.otp_provider = "msg91".into();
        c.msg91_auth_key = "k".into();
        c.msg91_template_id = "t".into();
        c.livekit_api_key = "APIkey".into();
        c.assert_prod_ready();
    }

    #[test]
    fn dev_shortcuts_only_in_dev_and_tests() {
        let mut c = Config::for_tests("x");
        assert!(c.allows_dev_shortcuts());
        c.env = "prod".into();
        assert!(!c.allows_dev_shortcuts());
    }
}
