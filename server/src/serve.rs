//! The accept loop. `axum::serve` waits forever for a slow client's headers
//! and takes any number of connections, so a few thousand half-open
//! connections ("slowloris") can use up the server's file handles. This loop
//! adds a header deadline, an overall connection cap, and a per-address cap
//! for when no proxy sits in front.

use std::collections::HashMap;
use std::net::{IpAddr, SocketAddr};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::Router;
use hyper_util::rt::{TokioExecutor, TokioIo, TokioTimer};
use hyper_util::server::conn::auto::Builder;
use tokio::net::TcpListener;
use tower::Service;

#[derive(Clone, Debug)]
pub struct Limits {
    /// Open connections across everyone.
    pub max_connections: usize,
    /// Open connections from one address. `None` behind a proxy, where every
    /// connection comes from the proxy itself.
    pub per_ip: Option<usize>,
    /// A client must send its full request headers within this.
    pub header_timeout: Duration,
}

impl Default for Limits {
    fn default() -> Self {
        Self { max_connections: 10_000, per_ip: Some(64), header_timeout: Duration::from_secs(10) }
    }
}

struct IpSlot {
    ip: IpAddr,
    table: Arc<Mutex<HashMap<IpAddr, usize>>>,
}

impl Drop for IpSlot {
    fn drop(&mut self) {
        let mut t = self.table.lock().unwrap();
        if let Some(n) = t.get_mut(&self.ip) {
            *n = n.saturating_sub(1);
            if *n == 0 {
                t.remove(&self.ip);
            }
        }
    }
}

pub async fn serve(listener: TcpListener, app: Router, limits: Limits) {
    let total = Arc::new(tokio::sync::Semaphore::new(limits.max_connections));
    let per_ip: Arc<Mutex<HashMap<IpAddr, usize>>> = Arc::default();
    let mut make = app.into_make_service_with_connect_info::<SocketAddr>();
    loop {
        let (stream, addr) = match listener.accept().await {
            Ok(x) => x,
            Err(e) => {
                // Out of file handles or similar: back off instead of spinning.
                tracing::warn!(error = %e, "accept failed");
                tokio::time::sleep(Duration::from_millis(50)).await;
                continue;
            }
        };
        let Ok(permit) = total.clone().try_acquire_owned() else {
            drop(stream);
            continue;
        };
        let slot = match limits.per_ip {
            Some(max) => {
                let ip = crate::client_ip::bucket(addr.ip()).parse::<IpAddr>().unwrap_or(addr.ip());
                let mut t = per_ip.lock().unwrap();
                let n = t.entry(ip).or_insert(0);
                if *n >= max {
                    drop(t);
                    drop(stream);
                    continue;
                }
                *n += 1;
                Some(IpSlot { ip, table: per_ip.clone() })
            }
            None => None,
        };
        let svc = match make.call(addr).await {
            Ok(s) => s,
            Err(never) => match never {},
        };
        let header_timeout = limits.header_timeout;
        tokio::spawn(async move {
            let _permit = permit;
            let _slot = slot;
            let hyper_svc = hyper::service::service_fn(move |req: hyper::Request<hyper::body::Incoming>| {
                let mut s = svc.clone();
                async move { s.call(req.map(axum::body::Body::new)).await }
            });
            let mut b = Builder::new(TokioExecutor::new());
            b.http1().timer(TokioTimer::new()).header_read_timeout(header_timeout);
            b.http2().timer(TokioTimer::new()).max_concurrent_streams(100).keep_alive_interval(Duration::from_secs(30));
            let _ = b.serve_connection_with_upgrades(TokioIo::new(stream), hyper_svc).await;
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    async fn start(limits: Limits) -> SocketAddr {
        let app = Router::new().route("/", axum::routing::get(|| async { "ok" }));
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(serve(listener, app, limits));
        addr
    }

    async fn closed(s: &mut tokio::net::TcpStream) -> bool {
        let mut buf = [0u8; 256];
        matches!(tokio::time::timeout(Duration::from_secs(3), s.read(&mut buf)).await, Ok(Ok(0)) | Ok(Err(_)) | Ok(Ok(_)))
    }

    #[tokio::test]
    async fn slow_headers_are_cut_off() {
        let addr = start(Limits { header_timeout: Duration::from_millis(500), ..Limits::default() }).await;
        let mut s = tokio::net::TcpStream::connect(addr).await.unwrap();
        s.write_all(b"GET / HTTP/1.1\r\nHost: x\r\n").await.unwrap();
        // Never finish the headers. The server must hang up (or answer 408).
        assert!(closed(&mut s).await, "the connection was still open");
        // A normal request still works.
        let mut ok = tokio::net::TcpStream::connect(addr).await.unwrap();
        ok.write_all(b"GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n").await.unwrap();
        let mut body = String::new();
        ok.read_to_string(&mut body).await.unwrap();
        assert!(body.contains("200 OK"), "{body}");
    }

    #[tokio::test]
    async fn one_address_cant_hold_every_connection() {
        let addr = start(Limits { per_ip: Some(3), header_timeout: Duration::from_secs(30), ..Limits::default() }).await;
        let mut held = vec![];
        for _ in 0..3 {
            let mut s = tokio::net::TcpStream::connect(addr).await.unwrap();
            s.write_all(b"GET / HTTP/1.1\r\n").await.unwrap();
            held.push(s);
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
        let mut fourth = tokio::net::TcpStream::connect(addr).await.unwrap();
        let _ = fourth.write_all(b"GET / HTTP/1.1\r\nHost: x\r\n\r\n").await;
        let mut buf = [0u8; 64];
        let n = tokio::time::timeout(Duration::from_secs(2), fourth.read(&mut buf)).await.expect("closed at once").unwrap_or(0);
        assert_eq!(n, 0, "the fourth connection from one address is dropped");
        drop(held);
    }
}
