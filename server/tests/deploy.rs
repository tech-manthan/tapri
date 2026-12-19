//! Round 3: checks on the deploy files, so a later edit can't quietly put the
//! database on the internet again. They read the files; they don't run Docker.

fn read(path: &str) -> String {
    std::fs::read_to_string(format!("{}/../deploy/{path}", env!("CARGO_MANIFEST_DIR"))).unwrap()
}

fn service(compose: &str, name: &str) -> String {
    let mut lines = compose.lines().skip_while(|l| *l != format!("  {name}:"));
    assert!(lines.next().is_some(), "no {name} service");
    // The service's own lines are indented by more than two spaces.
    lines.take_while(|l| l.is_empty() || l.starts_with("   ")).collect::<Vec<_>>().join("\n")
}

#[test]
fn only_caddy_and_livekit_media_face_the_internet() {
    let c = read("docker-compose.yml");
    for name in ["postgres", "server"] {
        assert!(!service(&c, name).contains("ports:"), "{name} must not publish ports");
    }
    assert!(!c.contains("redis"), "Redis isn't needed for one LiveKit node and was open with no password");
    let lk = service(&c, "livekit");
    assert!(!lk.contains("7880:7880"), "LiveKit's API goes through Caddy");
    assert!(service(&c, "caddy").contains("443:443"));
}

#[test]
fn no_default_database_password() {
    let c = read("docker-compose.yml");
    assert!(c.contains("POSTGRES_PASSWORD:?"), "the password must be set, not default to 'chat'");
    assert!(!c.contains("POSTGRES_PASSWORD:-"));
}

#[test]
fn livekit_secrets_stay_out_of_the_repo() {
    let y = read("livekit.yaml");
    assert!(!y.contains("keys:"), "LiveKit's key comes from LIVEKIT_KEYS in .env");
    assert!(y.contains("auto_create: false"));
    assert!(y.contains("level: warn"), "info-level logs record who met whom, with network addresses");
    assert!(read("docker-compose.yml").contains("LIVEKIT_KEYS"));
}

#[test]
fn caddy_sets_the_forwarded_address_and_header_deadlines() {
    let f = read("Caddyfile");
    assert!(f.contains("header_up X-Forwarded-For {remote_host}"));
    assert!(f.contains("read_header 10s"));
    assert!(f.contains("servers :80") && f.contains("http:// {"), "the plain-HTTP redirect needs its own header deadline");
    assert!(f.contains("Strict-Transport-Security"));
}

#[test]
fn the_server_runs_as_a_normal_user_in_a_locked_box() {
    let d = std::fs::read_to_string(format!("{}/Dockerfile", env!("CARGO_MANIFEST_DIR"))).unwrap();
    assert!(d.contains("\nUSER tapri"));
    assert!(d.contains("--locked"));
    let s = service(&read("docker-compose.yml"), "server");
    assert!(s.contains("read_only: true") && s.contains("cap_drop: [ALL]") && s.contains("no-new-privileges"));
}

#[test]
fn logs_dont_grow_forever() {
    let c = read("docker-compose.yml");
    assert!(c.contains("max-size") && c.contains("max-file"));
}
