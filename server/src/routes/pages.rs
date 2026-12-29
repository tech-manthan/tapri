//! Public web pages: account deletion (Play Store requires a web link),
//! grievance form, rules, privacy and terms. Plain HTML, no JS needed.

use axum::extract::{Form, State};
use axum::response::Html;
use serde::Deserialize;

use crate::client_ip::ClientIp;
use crate::routes::auth::{check_code, ip_limit, send_code};
use crate::routes::me::delete_account;
use crate::routes::safety::{file_grievance, GrievanceRequest};
use crate::state::AppState;

pub fn esc(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;").replace('\'', "&#39;")
}

fn page(title: &str, body: &str) -> Html<String> {
    Html(format!(
        r#"<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>{t} · Tapri</title>
<style>
body{{font-family:"Plus Jakarta Sans",system-ui,sans-serif;max-width:560px;margin:0 auto;padding:24px;color:#16131F;background:#fff;line-height:1.5}}
h1{{font-size:26px;margin:8px 0 16px}} .brand{{color:#5B3DF5;font-weight:800;font-size:20px}}
label{{display:block;font-weight:600;margin:16px 0 6px}}
input,textarea,select{{width:100%;box-sizing:border-box;padding:14px;border:1px solid #D9D3EE;border-radius:16px;font:inherit;background:#F4F1FF}}
button{{margin-top:20px;width:100%;height:56px;border:0;border-radius:16px;background:#5B3DF5;color:#fff;font:inherit;font-weight:700}}
button.danger{{background:#D2353B}} .note{{color:#5A5568;font-size:14px}} .err{{color:#D2353B;font-weight:600}} .ok{{color:#0E8A5A;font-weight:600}}
@media (prefers-color-scheme:dark){{body{{background:#0F0D16;color:#F3F1FA}}input,textarea,select{{background:#1C1928;border-color:#2C2840;color:#F3F1FA}}.note{{color:#ABA6BD}}.brand{{color:#8C76FF}}}}
</style></head><body><div class="brand">Tapri</div>{b}
<p class="note" style="margin-top:40px"><a href="/rules">Rules</a> · <a href="/privacy">Privacy</a> · <a href="/terms">Terms</a> · <a href="/grievance">Grievance officer</a> · <a href="/account/delete">Delete account</a></p>
</body></html>"#,
        t = esc(title),
        b = body
    ))
}

fn delete_form(msg: &str, phone: &str, code_step: bool) -> String {
    let code = if code_step {
        r#"<label for="code">6-digit code from the SMS</label><input id="code" name="code" inputmode="numeric" maxlength="6" required>
<button class="danger" name="step" value="confirm">Delete my account</button>"#
    } else {
        r#"<button name="step" value="send">Send code</button>"#
    };
    format!(
        r#"<h1>Delete your Tapri account</h1>
<p>This removes your number, birth date, nickname, interests, friends and coins. We keep a record of who you matched with for 90 days, and any ban, as Indian law requires. Chats were never stored.</p>
{msg}
<form method="post" action="/account/delete">
<label for="phone">Mobile number</label><input id="phone" name="phone" value="{p}" inputmode="tel" placeholder="98765 43210" required>
{code}</form>"#,
        p = esc(phone)
    )
}

pub async fn delete_page() -> Html<String> {
    page("Delete account", &delete_form("", "", false))
}

#[derive(Deserialize)]
pub struct DeleteForm {
    pub phone: String,
    pub code: Option<String>,
    pub step: String,
}

pub async fn delete_submit(State(state): State<AppState>, ClientIp(ip): ClientIp, Form(f): Form<DeleteForm>) -> Html<String> {
    let err = |m: &str| format!(r#"<p class="err">{}</p>"#, esc(m));
    let (what, max) = if f.step == "send" { ("web-delete-send", 5) } else { ("web-delete-check", 20) };
    if let Err(e) = ip_limit(&state, what, &ip, max, 3600) {
        return page("Delete account", &delete_form(&err(&e.message), &f.phone, f.step != "send"));
    }
    if f.step == "send" {
        return match send_code(&state, &f.phone).await {
            Ok(_) => page("Delete account", &delete_form(r#"<p class="ok">We sent a code if this number has an account.</p>"#, &f.phone, true)),
            Err(e) => page("Delete account", &delete_form(&err(&e.message), &f.phone, false)),
        };
    }
    let code = f.code.unwrap_or_default();
    match check_code(&state, &f.phone, &code).await {
        Ok((_, ph)) => {
            let user: Option<(uuid::Uuid,)> = sqlx::query_as("SELECT id FROM users WHERE phone_hash = $1 AND status <> 'deleted'")
                .bind(&ph)
                .fetch_optional(&state.db)
                .await
                .ok()
                .flatten();
            if let Some((id,)) = user {
                if delete_account(&state, id).await.is_err() {
                    return page("Delete account", &delete_form(&err("Something went wrong. Try again."), &f.phone, true));
                }
            }
            page("Account deleted", "<h1>Your account is deleted</h1><p>If this number had a Tapri account, it is gone now.</p>")
        }
        Err(e) => page("Delete account", &delete_form(&err(&e.message), &f.phone, true)),
    }
}

fn grievance_form(msg: &str) -> String {
    format!(
        r#"<h1>Grievance officer</h1>
<p>Under India's IT Rules, 2021 you can raise a complaint with our grievance officer. We acknowledge within 24 hours and resolve within 15 days.</p>
<p class="note">Grievance officer: GRIEVANCE_OFFICER_NAME, GRIEVANCE_OFFICER_EMAIL</p>
{msg}
<form method="post" action="/grievance">
<label for="contact">Your email or phone</label><input id="contact" name="contact" required maxlength="120">
<label for="category">About</label><select id="category" name="category">
<option value="content">Something someone said or showed</option><option value="account">My account or a ban</option>
<option value="privacy">My data</option><option value="other">Something else</option></select>
<label for="message">What happened</label><textarea id="message" name="message" rows="6" required minlength="10" maxlength="4000"></textarea>
<button>Send</button></form>"#
    )
}

pub async fn grievance_page() -> Html<String> {
    page("Grievance", &grievance_form(""))
}

pub async fn grievance_submit(State(state): State<AppState>, ClientIp(ip): ClientIp, Form(g): Form<GrievanceRequest>) -> Html<String> {
    if !state.limiter.check("web-grievance", 60, std::time::Duration::from_secs(60))
        || ip_limit(&state, "web-grievance-ip", &ip, 5, 3600).is_err()
    {
        return page("Grievance", &grievance_form(r#"<p class="err">Too many requests. Try again in a minute.</p>"#));
    }
    match file_grievance(&state, None, &g).await {
        Ok(id) => page(
            "Grievance received",
            &format!("<h1>We got it</h1><p>Your reference is <b>{}</b>. We'll reply within 24 hours.</p>", id),
        ),
        Err(e) => page("Grievance", &grievance_form(&format!(r#"<p class="err">{}</p>"#, esc(&e.message)))),
    }
}

pub const RULES: &[&str] = &[
    "You must be 18 or older.",
    "Be kind. No hate, threats, bullying or harassment.",
    "No nudity or sexual content, and nothing involving minors, ever.",
    "Don't share phone numbers, social handles, links or money requests.",
    "Don't pretend to be someone else.",
    "If someone makes you uncomfortable, tap Report. The last 20 messages go to our team, only for review.",
];

pub async fn rules_page(State(state): State<AppState>) -> Html<String> {
    let items: String = RULES.iter().map(|r| format!("<li>{}</li>", esc(r))).collect();
    page(
        "Rules",
        &format!(
            "<h1>Tapri community rules</h1><p class=\"note\">Version {}</p><ol>{items}</ol><p>Breaking these gets you paused or banned. Under-18 accounts are removed.</p>",
            state.cfg.rules_version
        ),
    )
}

pub async fn privacy_page() -> Html<String> {
    page("Privacy", r#"<h1>Privacy policy</h1>
<p class="note">Draft. Have a lawyer review before launch (DPDP Act, 2023).</p>
<ul>
<li><b>Chats are not stored.</b> Messages go phone to phone through our live server and are never saved, on our servers or in their logs. The one exception: when you report someone, your phone sends the last 20 messages of that chat with the report. They are deleted when the report is handled, or after 30 days at the latest.</li>
<li><b>What we keep about you:</b> your phone number, encrypted, and a keyed hash of it (to sign you in and to stop banned people coming back); your date of birth, encrypted, and birth year; your nickname, avatar, interests, languages and region; coins, Plus status and purchases; and a random id for each phone you sign in on.</li>
<li><b>Who you matched with</b> and when is kept for 90 days for safety and lawful requests, then deleted. Reports you make or that are made about you are kept until handled, then for 90 days.</li>
<li><b>When you delete your account,</b> your number, birth date, profile, friends, blocks and coins are removed at once. We keep the phone ids and a keyed hash of your number for up to 30 days so deleting can't be used to dodge a ban or a review, plus any ban, the 90-day match record, open reports and purchase records that tax law needs.</li>
<li><b>Games:</b> moves go phone to phone. For games that win coins, both phones send the moves to us at the end so we can check the winner; we check them in memory and drop them, and keep only who won, for 90 days.</li>
<li><b>View-once photos</b> go phone to phone and are never on our servers. Both phones check a photo for nudity on the phone itself. We keep a record that a photo was sent, from whom to whom and when (not the photo), for 30 days.</li>
<li><b>Getting verified:</b> the selfie you send is stored encrypted until someone on our team checks it, then deleted at once; if nobody has checked it within 7 days, it is deleted anyway.</li>
<li><b>Rooms:</b> room messages go phone to phone and are never stored, as in one-to-one chats. We keep which rooms you joined and when for 90 days, so reports can be checked. Tips are kept as purchase records.</li>
<li><b>Translation</b> happens on your phone. The first time you use it, your phone downloads a language pack from Google (ML Kit); your messages are never sent anywhere to be translated.</li>
<li><b>Watching together</b> plays the video in YouTube's player (youtube-nocookie.com), so YouTube sees your device while it plays, and when you tap to see a video's title.</li>
<li><b>Ads:</b> we show Google AdMob ads, which may use your device's advertising ID. You can reset or limit it in Android settings.</li>
<li><b>Delete:</b> in the app under Me, or at <a href="/account/delete">/account/delete</a>.</li>
<li><b>Contact:</b> our <a href="/grievance">grievance officer</a>.</li>
</ul>"#)
}

pub async fn terms_page() -> Html<String> {
    page("Terms", r#"<h1>Terms of use</h1>
<p class="note">Draft. Have a lawyer review before launch.</p>
<p>By using Tapri you confirm you are 18 or older and agree to follow the <a href="/rules">rules</a>. We may pause or ban accounts that break them. Plus and coins are sold through Google Play; refunds follow Google Play's policy. Tapri is provided as is.</p>"#)
}
