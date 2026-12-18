//! GooglePlayVerifier against a fake Play Developer API.
use std::sync::{Arc, Mutex};

use axum::extract::{Path, State};
use axum::routing::{get, post};
use axum::{Json, Router};
use serde_json::{json, Value};
use tapri_server::billing::{account_tag, GooglePlayVerifier, PurchaseVerifier, StaticToken, Verified};
use uuid::Uuid;

#[derive(Clone, Default)]
struct Fake {
    acks: Arc<Mutex<Vec<String>>>,
    user: String,
}

async fn sub(State(f): State<Fake>, Path((_pkg, token)): Path<(String, String)>) -> Result<Json<Value>, axum::http::StatusCode> {
    let exp = (chrono::Utc::now() + chrono::Duration::days(30)).to_rfc3339();
    let (state, account) = match token.as_str() {
        "good" => ("SUBSCRIPTION_STATE_ACTIVE", f.user.clone()),
        "other_account" => ("SUBSCRIPTION_STATE_ACTIVE", "someoneelse".into()),
        "expired" => ("SUBSCRIPTION_STATE_EXPIRED", f.user.clone()),
        _ => return Err(axum::http::StatusCode::NOT_FOUND),
    };
    Ok(Json(json!({
        "subscriptionState": state,
        "acknowledgementState": "ACKNOWLEDGEMENT_STATE_PENDING",
        "externalAccountIdentifiers": { "obfuscatedExternalAccountId": account },
        "lineItems": [{ "productId": "plus_monthly", "expiryTime": exp }],
    })))
}

async fn product(State(f): State<Fake>, Path((_pkg, _pid, token)): Path<(String, String, String)>) -> Result<Json<Value>, axum::http::StatusCode> {
    let (ps, cs) = match token.as_str() {
        "paid" => (0, 0),
        "pending" => (2, 0),
        "consumed" => (0, 1),
        _ => return Err(axum::http::StatusCode::NOT_FOUND),
    };
    Ok(Json(json!({ "purchaseState": ps, "consumptionState": cs, "obfuscatedExternalAccountId": f.user, "quantity": 1 })))
}

async fn act(State(f): State<Fake>, Path((_pkg, rest)): Path<(String, String)>) -> Json<Value> {
    f.acks.lock().unwrap().push(rest);
    Json(json!({}))
}

async fn act_product(State(f): State<Fake>, Path((_pkg, pid, token)): Path<(String, String, String)>) -> Json<Value> {
    f.acks.lock().unwrap().push(format!("products/{pid}/tokens/{token}"));
    Json(json!({}))
}

async fn verifier(user: Uuid) -> (GooglePlayVerifier, Fake) {
    let fake = Fake { acks: Default::default(), user: account_tag(user) };
    let app = Router::new()
        .route("/androidpublisher/v3/applications/{pkg}/purchases/subscriptionsv2/tokens/{token}", get(sub))
        .route("/androidpublisher/v3/applications/{pkg}/purchases/products/{pid}/tokens/{token}", get(product).post(act_product))
        .route("/androidpublisher/v3/applications/{pkg}/purchases/{*rest}", post(act))
        .with_state(fake.clone());
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    (
        GooglePlayVerifier {
            package: "in.tapri.tapri".into(),
            base_url: format!("http://{addr}"),
            tokens: Arc::new(StaticToken("t".into())),
            client: reqwest::Client::new(),
        },
        fake,
    )
}

#[tokio::test]
async fn subscription_is_checked_and_acknowledged() {
    let u = Uuid::new_v4();
    let (v, fake) = verifier(u).await;
    assert!(matches!(v.verify(u, "plus_monthly", "good").await, Ok(Verified::Subscription { .. })));
    assert_eq!(fake.acks.lock().unwrap().as_slice(), ["subscriptions/plus_monthly/tokens/good:acknowledge"]);
}

#[tokio::test]
async fn subscription_bought_by_another_account_is_refused() {
    let u = Uuid::new_v4();
    let (v, _) = verifier(u).await;
    assert!(v.verify(u, "plus_monthly", "other_account").await.is_err());
    // Someone replaying a real token under their own account:
    assert!(v.verify(Uuid::new_v4(), "plus_monthly", "good").await.is_err());
}

#[tokio::test]
async fn ended_or_unknown_subscription_is_refused() {
    let u = Uuid::new_v4();
    let (v, _) = verifier(u).await;
    assert!(v.verify(u, "plus_monthly", "expired").await.is_err());
    assert!(v.verify(u, "plus_monthly", "made_up").await.is_err());
    assert!(v.verify(u, "free_money", "good").await.is_err());
}

#[tokio::test]
async fn coins_are_consumed_once_paid() {
    let u = Uuid::new_v4();
    let (v, fake) = verifier(u).await;
    assert_eq!(v.verify(u, "coins_150", "paid").await, Ok(Verified::Coins { amount: 150 }));
    assert_eq!(fake.acks.lock().unwrap().as_slice(), ["products/coins_150/tokens/paid:consume"]);
    assert!(v.verify(u, "coins_150", "pending").await.is_err());
    assert!(v.verify(u, "coins_150", "consumed").await.is_err());
}

#[tokio::test]
async fn tokens_cannot_reach_other_api_paths() {
    let u = Uuid::new_v4();
    let (v, fake) = verifier(u).await;
    for t in ["../../../x", "good/../../y", "a?b=c", "a#b", ""] {
        assert!(v.verify(u, "plus_monthly", t).await.is_err(), "{t}");
    }
    assert!(fake.acks.lock().unwrap().is_empty());
}
