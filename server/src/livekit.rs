//! LiveKit access tokens and the room service.
//!
//! Chat text travels phone -> LiveKit -> phone as data packets. This server only
//! creates two-person rooms and hands out short-lived tokens for them.

use async_trait::async_trait;
use jsonwebtoken::{encode, EncodingKey, Header};
use serde::{Deserialize, Serialize};
use serde_json::json;

#[derive(Debug, Serialize, Deserialize, Default, Clone, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct VideoGrant {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub room: Option<String>,
    #[serde(skip_serializing_if = "std::ops::Not::not", default)]
    pub room_join: bool,
    #[serde(skip_serializing_if = "std::ops::Not::not", default)]
    pub room_create: bool,
    #[serde(skip_serializing_if = "std::ops::Not::not", default)]
    pub room_admin: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub can_publish: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub can_publish_data: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub can_subscribe: Option<bool>,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct Claims {
    pub iss: String,
    pub sub: String,
    pub nbf: i64,
    pub exp: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    pub video: VideoGrant,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub metadata: Option<String>,
}

#[derive(Clone)]
pub struct TokenMinter {
    api_key: String,
    api_secret: String,
}

impl TokenMinter {
    pub fn new(api_key: &str, api_secret: &str) -> Self {
        Self { api_key: api_key.into(), api_secret: api_secret.into() }
    }

    fn sign(&self, sub: &str, name: Option<String>, video: VideoGrant, ttl_secs: i64) -> String {
        let now = chrono::Utc::now().timestamp();
        let claims = Claims {
            iss: self.api_key.clone(),
            sub: sub.into(),
            nbf: now - 5,
            exp: now + ttl_secs,
            name,
            video,
            metadata: None,
        };
        encode(&Header::default(), &claims, &EncodingKey::from_secret(self.api_secret.as_bytes()))
            .expect("token signing")
    }

    /// Token for one user to join one chat room. `media` allows audio/video tracks
    /// (voice and video calls); text chat only gets data packets.
    pub fn join_token(&self, room: &str, identity: &str, display_name: &str, media: bool) -> String {
        self.sign(
            identity,
            Some(display_name.into()),
            VideoGrant {
                room: Some(room.into()),
                room_join: true,
                can_publish: Some(media),
                can_publish_data: Some(true),
                can_subscribe: Some(true),
                ..Default::default()
            },
            // The token only has to be valid when the phone joins.
            5 * 60,
        )
    }

    pub fn admin_token(&self, room: Option<&str>) -> String {
        self.sign(
            "tapri-server",
            None,
            VideoGrant {
                room: room.map(String::from),
                room_create: true,
                room_admin: true,
                ..Default::default()
            },
            60,
        )
    }
}

#[async_trait]
pub trait RoomService: Send + Sync {
    async fn create_room(&self, name: &str, max_participants: u32) -> Result<(), String>;
    async fn delete_room(&self, name: &str) -> Result<(), String>;
}

/// Talks to a LiveKit server's Twirp room service.
pub struct HttpRoomService {
    pub base_url: String,
    pub minter: TokenMinter,
    pub client: reqwest::Client,
}

impl HttpRoomService {
    async fn call(&self, method: &str, room: &str, body: serde_json::Value) -> Result<(), String> {
        let url = format!("{}/twirp/livekit.RoomService/{method}", self.base_url.trim_end_matches('/'));
        let res = self
            .client
            .post(url)
            .bearer_auth(self.minter.admin_token(Some(room)))
            .json(&body)
            .send()
            .await
            .map_err(|e| e.to_string())?;
        if res.status().is_success() || res.status().as_u16() == 404 {
            Ok(())
        } else {
            Err(format!("LiveKit {method} returned {}", res.status()))
        }
    }
}

#[async_trait]
impl RoomService for HttpRoomService {
    async fn create_room(&self, name: &str, max_participants: u32) -> Result<(), String> {
        self.call(
            "CreateRoom",
            name,
            json!({ "name": name, "empty_timeout": 30, "departure_timeout": 5, "max_participants": max_participants }),
        )
        .await
    }
    async fn delete_room(&self, name: &str) -> Result<(), String> {
        self.call("DeleteRoom", name, json!({ "room": name })).await
    }
}

/// Used in tests: records calls and does nothing.
#[derive(Default)]
pub struct FakeRoomService {
    pub calls: std::sync::Mutex<Vec<String>>,
}

#[async_trait]
impl RoomService for FakeRoomService {
    async fn create_room(&self, name: &str, _max: u32) -> Result<(), String> {
        self.calls.lock().unwrap().push(format!("create:{name}"));
        Ok(())
    }
    async fn delete_room(&self, name: &str) -> Result<(), String> {
        self.calls.lock().unwrap().push(format!("delete:{name}"));
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use jsonwebtoken::{decode, DecodingKey, Validation};

    #[test]
    fn join_token_grants_one_room_data_only() {
        let m = TokenMinter::new("key", "a-very-long-secret-for-testing-tokens");
        let t = m.join_token("m_room1", "user-1", "ChaiCoder", false);
        let mut v = Validation::default();
        v.set_issuer(&["key"]);
        let data = decode::<Claims>(&t, &DecodingKey::from_secret(b"a-very-long-secret-for-testing-tokens"), &v).unwrap();
        assert_eq!(data.claims.sub, "user-1");
        assert_eq!(data.claims.video.room.as_deref(), Some("m_room1"));
        assert!(data.claims.video.room_join);
        assert_eq!(data.claims.video.can_publish, Some(false));
        assert_eq!(data.claims.video.can_publish_data, Some(true));
        assert!(!data.claims.video.room_admin);
        assert!(data.claims.exp - data.claims.nbf <= 5 * 60 + 5);
    }

    #[test]
    fn grant_serialises_with_livekit_names() {
        let g = VideoGrant { room: Some("r".into()), room_join: true, can_publish_data: Some(true), ..Default::default() };
        let s = serde_json::to_value(&g).unwrap();
        assert_eq!(s, json!({"room":"r","roomJoin":true,"canPublishData":true}));
    }
}
