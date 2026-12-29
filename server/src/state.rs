use std::sync::Arc;

use sqlx::PgPool;

use crate::config::Config;
use crate::crypto::Crypto;
use crate::flags::FlagCache;
use crate::livekit::{RoomService, TokenMinter};
use crate::matching::{Cooldowns, Mailbox, Matcher, Presence, RateLimiter};
use crate::otp::OtpSender;
use crate::routes::matching::MatchFound;
use crate::buddy::BuddyProvider;
use crate::billing::PurchaseVerifier;

#[derive(Clone)]
pub struct AppState {
    pub db: PgPool,
    pub cfg: Arc<Config>,
    pub crypto: Arc<Crypto>,
    pub flags: Arc<FlagCache>,
    pub matcher: Arc<Matcher>,
    pub mailbox: Arc<Mailbox<MatchFound>>,
    pub presence: Arc<Presence>,
    pub cooldowns: Arc<Cooldowns>,
    pub limiter: Arc<RateLimiter>,
    pub otp: Arc<dyn OtpSender>,
    pub rooms: Arc<dyn RoomService>,
    pub minter: TokenMinter,
    pub buddy: Arc<dyn BuddyProvider>,
    pub billing: Arc<dyn PurchaseVerifier>,
    pub ssv: Arc<dyn crate::ssv::SsvKeys>,
    pub games: Arc<crate::routes::games::GameReports>,
    pub room_hub: Arc<crate::routes::rooms::RoomHub>,
}

impl AppState {
    pub fn new(
        db: PgPool,
        cfg: Config,
        otp: Arc<dyn OtpSender>,
        rooms: Arc<dyn RoomService>,
        buddy: Arc<dyn BuddyProvider>,
        billing: Arc<dyn PurchaseVerifier>,
    ) -> Self {
        Self {
            crypto: Arc::new(Crypto::new(&cfg.phone_pepper, &cfg.data_key_hex)),
            minter: TokenMinter::new(&cfg.livekit_api_key, &cfg.livekit_api_secret),
            db,
            cfg: Arc::new(cfg),
            flags: Arc::new(FlagCache::new()),
            matcher: Arc::new(Matcher::new()),
            mailbox: Arc::new(Mailbox::default()),
            presence: Arc::new(Presence::default()),
            cooldowns: Arc::new(Cooldowns::default()),
            limiter: Arc::new(RateLimiter::default()),
            otp,
            rooms,
            buddy,
            billing,
            ssv: Arc::new(crate::ssv::GoogleSsvKeys {
                fetched: std::sync::Mutex::new(None),
                url: std::env::var("ADMOB_SSV_KEYS_URL").unwrap_or_else(|_| crate::ssv::GOOGLE_KEYS_URL.into()),
                client: crate::http_client(),
                cache: Default::default(),
            }),
            games: Arc::new(Default::default()),
            room_hub: Arc::new(Default::default()),
        }
    }
}
