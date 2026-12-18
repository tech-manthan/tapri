//! The caller's network address, for per-address rate limits.

use std::net::SocketAddr;

use axum::extract::{ConnectInfo, FromRequestParts};
use axum::http::request::Parts;
use axum::http::HeaderMap;

use crate::state::AppState;

/// The address a request came from. With `TRUST_PROXY=true` it is the last
/// `X-Forwarded-For` entry, which our own proxy appends; earlier entries can be
/// written by the caller and are ignored. Without it, the socket's peer address.
pub struct ClientIp(pub String);

pub fn from_parts(headers: &HeaderMap, peer: Option<SocketAddr>, trust_proxy: bool) -> String {
    if trust_proxy {
        if let Some(last) = headers
            .get_all("x-forwarded-for")
            .iter()
            .filter_map(|v| v.to_str().ok())
            .flat_map(|v| v.split(','))
            .map(str::trim).rfind(|s| !s.is_empty())
        {
            if let Ok(ip) = last.parse::<std::net::IpAddr>() {
                return ip.to_string();
            }
        }
    }
    peer.map(|p| p.ip().to_string()).unwrap_or_else(|| "unknown".into())
}

impl FromRequestParts<AppState> for ClientIp {
    type Rejection = std::convert::Infallible;

    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> Result<Self, Self::Rejection> {
        let peer = parts.extensions.get::<ConnectInfo<SocketAddr>>().map(|c| c.0);
        Ok(ClientIp(from_parts(&parts.headers, peer, state.cfg.trust_proxy)))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::http::HeaderValue;

    #[test]
    fn only_the_last_forwarded_entry_counts_and_only_behind_our_proxy() {
        let mut h = HeaderMap::new();
        h.append("x-forwarded-for", HeaderValue::from_static("1.1.1.1, 2.2.2.2"));
        h.append("x-forwarded-for", HeaderValue::from_static("3.3.3.3"));
        let peer: SocketAddr = "10.0.0.9:5000".parse().unwrap();
        assert_eq!(from_parts(&h, Some(peer), true), "3.3.3.3");
        assert_eq!(from_parts(&h, Some(peer), false), "10.0.0.9");
        let mut junk = HeaderMap::new();
        junk.append("x-forwarded-for", HeaderValue::from_static("not-an-ip"));
        assert_eq!(from_parts(&junk, Some(peer), true), "10.0.0.9");
        assert_eq!(from_parts(&HeaderMap::new(), None, true), "unknown");
    }
}
