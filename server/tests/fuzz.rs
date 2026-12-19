//! Round 3: property tests ("fuzzing") for everything that reads untrusted
//! text. Each runs thousands of random inputs; none may panic, and outputs
//! must keep their promises.

use std::collections::HashMap;

use axum::http::{HeaderMap, HeaderValue};
use proptest::prelude::*;
use tapri_server::validate::{check_text, clean_tags, normalize_phone, valid_nickname, valid_region};

proptest! {
    #![proptest_config(ProptestConfig { cases: 4000, .. ProptestConfig::default() })]

    #[test]
    fn phone_numbers_come_out_one_shape_or_not_at_all(s in "\\PC{0,40}") {
        if let Some(p) = normalize_phone(&s) {
            prop_assert!(p.starts_with("+91"));
            prop_assert_eq!(p.len(), 13);
            prop_assert!(p[3..].bytes().all(|b| b.is_ascii_digit()));
            prop_assert!(matches!(p.as_bytes()[3], b'6'..=b'9'));
        }
    }

    #[test]
    fn a_nickname_that_passes_carries_no_contact_details(s in "\\PC{0,60}") {
        if let Ok(n) = valid_nickname(&s) {
            prop_assert!(check_text(&n).is_ok(), "{n}");
            prop_assert!(n.chars().count() <= 24);
            prop_assert!(!n.chars().any(char::is_control));
        }
    }

    #[test]
    fn a_region_that_passes_carries_no_contact_details(s in "\\PC{0,80}") {
        if let Ok(Some(r)) = valid_region(&s) {
            prop_assert!(check_text(&r).is_ok(), "{r}");
            prop_assert!(r.chars().count() <= 40);
        }
    }

    #[test]
    fn tags_are_bounded(items in proptest::collection::vec("\\PC{0,50}", 0..40)) {
        let t = clean_tags(&items, 10, 24);
        prop_assert!(t.len() <= 10);
        prop_assert!(t.iter().all(|x| x.chars().count() <= 24 && !x.is_empty()));
    }

    #[test]
    fn the_text_filter_never_panics(s in "\\PC{0,2000}") {
        let _ = check_text(&s);
    }

    #[test]
    fn forwarded_for_never_panics_and_only_gives_addresses(h in "[ -~]{0,200}") {
        let mut headers = HeaderMap::new();
        if let Ok(v) = HeaderValue::from_str(&h) {
            headers.insert("x-forwarded-for", v);
        }
        let ip = tapri_server::client_ip::from_parts(&headers, None, true);
        prop_assert!(ip == "unknown" || ip.parse::<std::net::IpAddr>().is_ok() || ip.ends_with("::/64"), "{ip}");
    }

    #[test]
    fn ad_callbacks_never_panic_and_junk_never_passes(q in "[ -~]{0,400}") {
        let rt = tokio::runtime::Builder::new_current_thread().build().unwrap();
        let keys = tapri_server::ssv::StaticSsvKeys(HashMap::new());
        let r = rt.block_on(tapri_server::ssv::verify(&keys, &q));
        prop_assert!(r.is_err());
    }

    #[test]
    fn google_key_files_never_panic(s in "\\PC{0,300}") {
        let v: serde_json::Value = serde_json::from_str(&s).unwrap_or(serde_json::Value::String(s));
        let _ = tapri_server::ssv::parse_keys(&v);
    }
}
