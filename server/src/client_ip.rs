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
                return bucket(ip);
            }
        }
    }
    peer.map(|p| bucket(p.ip())).unwrap_or_else(|| "unknown".into())
}

/// The key a rate limit counts under. One IPv6 customer usually gets a whole
/// /64 (2^64 addresses), so IPv6 counts per /64; otherwise an attacker could
/// take a fresh address for every request.
pub fn bucket(ip: std::net::IpAddr) -> String {
    match ip {
        std::net::IpAddr::V4(v4) => v4.to_string(),
        std::net::IpAddr::V6(v6) => match v6.to_ipv4_mapped() {
            Some(v4) => v4.to_string(),
            None => {
                let s = v6.segments();
                format!("{:x}:{:x}:{:x}:{:x}::/64", s[0], s[1], s[2], s[3])
            }
        },
    }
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

    #[test]
    fn ipv6_counts_per_slash_64() {
        let a = bucket("2001:db8:1:2:aaaa::1".parse().unwrap());
        let b = bucket("2001:db8:1:2:bbbb:cccc:dddd:eeee".parse().unwrap());
        assert_eq!(a, b);
        assert_ne!(a, bucket("2001:db8:1:3::1".parse().unwrap()));
        assert_eq!(bucket("::ffff:10.1.2.3".parse().unwrap()), "10.1.2.3");
        assert_eq!(bucket("10.1.2.3".parse().unwrap()), "10.1.2.3");
    }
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
