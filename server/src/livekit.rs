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
    /// Which kinds of track the holder may publish ("microphone", "camera").
    /// Without this, `can_publish` allows every source, screen sharing included.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub can_publish_sources: Option<Vec<String>>,
    /// Stops a phone from rewriting its own name or metadata mid-chat.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub can_update_own_metadata: Option<bool>,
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

    /// Token for one user to join one chat room. Text chat gets data packets
    /// only; voice adds the microphone, video the microphone and camera. Nothing
    /// else (no screen sharing, no renaming yourself).
    pub fn join_token(&self, room: &str, identity: &str, display_name: &str, mode: &str) -> String {
        let sources: Vec<String> = match mode {
            "voice" => vec!["microphone".into()],
            "video" => vec!["microphone".into(), "camera".into()],
            _ => vec![],
        };
        self.sign(
            identity,
            Some(display_name.into()),
            VideoGrant {
                room: Some(room.into()),
                room_join: true,
                can_publish: Some(!sources.is_empty()),
                can_publish_data: Some(true),
                can_subscribe: Some(true),
                can_publish_sources: if sources.is_empty() { None } else { Some(sources) },
                can_update_own_metadata: Some(false),
                ..Default::default()
            },
            // The token only has to be valid when the phone joins.
            5 * 60,
        )
    }

    /// Token for a group, voice or creator room. Everyone can send data
    /// (chat); only speakers may publish their microphone, and nobody can
    /// publish a camera or screen.
    pub fn room_token(&self, room: &str, identity: &str, display_name: &str, speak: bool) -> String {
        self.sign(
            identity,
            Some(display_name.into()),
            VideoGrant {
                room: Some(room.into()),
                room_join: true,
                can_publish: Some(speak),
                can_publish_data: Some(true),
                can_subscribe: Some(true),
                can_publish_sources: Some(if speak { vec!["microphone".into()] } else { vec![] }),
                can_update_own_metadata: Some(false),
                ..Default::default()
            },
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
    /// Identities of the people in a room right now.
    async fn participants(&self, name: &str) -> Result<Vec<String>, String>;
    /// Sends a packet from the server itself. Phones know it's ours because
    /// it has no sender, which no phone can fake.
    async fn send_data(&self, room: &str, data: &[u8], topic: &str, to: &[String]) -> Result<(), String>;
    /// Takes someone out of a room (a host removing them, or a ban).
    async fn remove_participant(&self, room: &str, identity: &str) -> Result<(), String>;
    /// Lets someone in a voice room speak, or stops them.
    async fn set_speaker(&self, room: &str, identity: &str, speak: bool) -> Result<(), String>;
}

/// Talks to a LiveKit server's Twirp room service.
pub struct HttpRoomService {
    pub base_url: String,
    pub minter: TokenMinter,
    pub client: reqwest::Client,
}

impl HttpRoomService {
    async fn call(&self, method: &str, room: &str, body: serde_json::Value) -> Result<(), String> {
        self.call_json(method, room, body).await.map(|_| ())
    }

    async fn call_json(&self, method: &str, room: &str, body: serde_json::Value) -> Result<serde_json::Value, String> {
        let url = format!("{}/twirp/livekit.RoomService/{method}", self.base_url.trim_end_matches('/'));
        let res = self
            .client
            .post(url)
            .bearer_auth(self.minter.admin_token(Some(room)))
            .json(&body)
            .send()
            .await
            .map_err(|e| e.to_string())?;
        if res.status().as_u16() == 404 {
            Ok(serde_json::Value::Null)
        } else if res.status().is_success() {
            res.json().await.map_err(|e| e.to_string())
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
    async fn send_data(&self, room: &str, data: &[u8], topic: &str, to: &[String]) -> Result<(), String> {
        use base64::Engine;
        self.call(
            "SendData",
            room,
            json!({
                "room": room,
                "data": base64::engine::general_purpose::STANDARD.encode(data),
                "kind": "RELIABLE",
                "topic": topic,
                "destination_identities": to,
            }),
        )
        .await
    }
    async fn remove_participant(&self, room: &str, identity: &str) -> Result<(), String> {
        self.call("RemoveParticipant", room, json!({ "room": room, "identity": identity })).await
    }
    async fn set_speaker(&self, room: &str, identity: &str, speak: bool) -> Result<(), String> {
        self.call(
            "UpdateParticipant",
            room,
            json!({
                "room": room,
                "identity": identity,
                "permission": {
                    "can_subscribe": true,
                    "can_publish": speak,
                    "can_publish_data": true,
                    "can_publish_sources": if speak { vec!["MICROPHONE"] } else { vec![] },
                    "can_update_metadata": false,
                }
            }),
        )
        .await
    }
    async fn participants(&self, name: &str) -> Result<Vec<String>, String> {
        let v = self.call_json("ListParticipants", name, json!({ "room": name })).await?;
        Ok(v["participants"]
            .as_array()
            .map(|a| a.iter().filter_map(|p| p["identity"].as_str().map(String::from)).collect())
            .unwrap_or_default())
    }
}

/// Used in tests: records calls and does nothing. `present` is who
/// `participants` reports as still in every room; when it's `None` the check
/// fails, as if LiveKit couldn't be reached.
#[derive(Default)]
pub struct FakeRoomService {
    pub calls: std::sync::Mutex<Vec<String>>,
    pub present: std::sync::Mutex<Option<Vec<String>>>,
    /// Packets the server sent: (room, topic, to, data).
    pub sent: std::sync::Mutex<Vec<(String, String, Vec<String>, serde_json::Value)>>,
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
    async fn send_data(&self, room: &str, data: &[u8], topic: &str, to: &[String]) -> Result<(), String> {
        let v = serde_json::from_slice(data).unwrap_or(serde_json::Value::Null);
        self.sent.lock().unwrap().push((room.into(), topic.into(), to.to_vec(), v));
        Ok(())
    }
    async fn remove_participant(&self, room: &str, identity: &str) -> Result<(), String> {
        self.calls.lock().unwrap().push(format!("remove:{room}:{identity}"));
        Ok(())
    }
    async fn set_speaker(&self, room: &str, identity: &str, speak: bool) -> Result<(), String> {
        self.calls.lock().unwrap().push(format!("speaker:{room}:{identity}:{speak}"));
        Ok(())
    }
    async fn participants(&self, _name: &str) -> Result<Vec<String>, String> {
        self.present.lock().unwrap().clone().ok_or_else(|| "no LiveKit in tests".into())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use jsonwebtoken::{decode, DecodingKey, Validation};

    #[test]
    fn join_token_grants_one_room_data_only() {
        let m = TokenMinter::new("key", "a-very-long-secret-for-testing-tokens");
        let t = m.join_token("m_room1", "user-1", "ChaiCoder", "text");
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
        assert_eq!(data.claims.video.can_publish_sources, None);
        assert_eq!(data.claims.video.can_update_own_metadata, Some(false));
    }

    #[test]
    fn voice_and_video_tokens_only_allow_their_own_tracks() {
        let m = TokenMinter::new("key", "a-very-long-secret-for-testing-tokens");
        let mut v = Validation::default();
        v.set_issuer(&["key"]);
        let key = DecodingKey::from_secret(b"a-very-long-secret-for-testing-tokens");
        let voice = decode::<Claims>(&m.join_token("r", "u", "n", "voice"), &key, &v).unwrap().claims.video;
        assert_eq!(voice.can_publish, Some(true));
        assert_eq!(voice.can_publish_sources, Some(vec!["microphone".to_string()]));
        let video = decode::<Claims>(&m.join_token("r", "u", "n", "video"), &key, &v).unwrap().claims.video;
        assert_eq!(video.can_publish_sources, Some(vec!["microphone".to_string(), "camera".to_string()]));
        assert!(!video.room_create && !video.room_admin);
    }

    #[test]
    fn grant_serialises_with_livekit_names() {
        let g = VideoGrant { room: Some("r".into()), room_join: true, can_publish_data: Some(true), ..Default::default() };
        let s = serde_json::to_value(&g).unwrap();
        assert_eq!(s, json!({"room":"r","roomJoin":true,"canPublishData":true}));
    }
}
