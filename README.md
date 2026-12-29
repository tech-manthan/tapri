# Tapri

Random one-to-one chat for India, Android first. Text chat travels over LiveKit
data packets straight between the two phones; **the server never sees or stores
messages**. The one exception is a report: the reporter's phone sends the last
20 messages of that chat, which are kept only until a moderator handles it.

```
app/      Flutter app (Android first)
server/   Rust server: sign-in, matching, LiveKit tokens, feature flags,
          reports and bans, admin dashboard, account deletion and grievance pages
deploy/   docker-compose: Caddy (HTTPS) + LiveKit + Postgres + server
docs/     plan.md (the full product plan), design/ (mobile screens: open
          docs/design/index.html), brand/ (logo options; chosen:
          3-chai-from-above, see docs/brand/CHOSEN.md), security/
          (the security review: docs/security/report.md)
```

## Run locally

```bash
cp deploy/.env.example deploy/.env    # then set POSTGRES_PASSWORD, LIVEKIT_API_KEY and LIVEKIT_API_SECRET
docker compose -f deploy/docker-compose.yml -f deploy/docker-compose.dev.yml --env-file deploy/.env up --build
```

The dev file publishes the server and LiveKit on this machine only and leaves
Caddy out. On a server, drop `-f deploy/docker-compose.dev.yml`, set
`TAPRI_DOMAIN` and `LIVEKIT_DOMAIN`, and Caddy gets HTTPS certificates for both.
Only ports 80, 443, 7881 and 50000-50100/udp face the internet.

* API: http://localhost:8080/v1/status
* Admin dashboard: http://localhost:8080/admin/ (sign in with `ADMIN_TOKEN`)
* Account deletion page (for the Play Store listing): http://localhost:8080/account/delete
* With `OTP_PROVIDER=dev` no SMS is sent and every code is `123456`.

### Server tests

```bash
cd server
DATABASE_URL=postgres://user@localhost:5432/postgres cargo test
```

The API tests create a fresh database per test, so the user needs `CREATEDB`.

## What you need to set up before launch

None of these are set up yet; the code has placeholders.

1. **LiveKit server** on a VPS with two domains pointed at it (`TAPRI_DOMAIN`,
   `LIVEKIT_DOMAIN`). Make your own `LIVEKIT_API_KEY` and `LIVEKIT_API_SECRET`
   in `deploy/.env`; LiveKit and the server both read them from there.
2. **SMS OTP**: an MSG91 account (or swap in Firebase phone auth), a DLT-registered
   sender and OTP template. Set `OTP_PROVIDER=msg91`, `MSG91_AUTH_KEY`, `MSG91_TEMPLATE_ID`.
3. **Secrets**: real values for `JWT_SECRET`, `PHONE_PEPPER`, `DATA_KEY_HEX`
   (`openssl rand -hex 32`) and `ADMIN_TOKEN`. The server refuses to start with
   `APP_ENV=prod` while placeholders remain.
4. **AdMob**: app ID and banner / rewarded ad unit IDs (the app uses Google's test IDs).
4a. **Release signing key** in `app/android/key.properties`. Release builds
   refuse to build without one, so a release APK is never signed with the
   public debug key.
5. **Google Play Console**: the app listing, Plus subscription and coin products
   (`plus_monthly`, `plus_yearly`, `coins_60`, `coins_150`, `coins_400`), and a
   service account so the server can verify purchases. Until then only `test_*`
   purchase tokens work, and never in prod.
6. **Grievance officer** name and email (IT Rules, 2021) in `server/src/routes/pages.rs`.
7. **Lawyer review** of the privacy policy and terms (DPDP Act, 2023, IT Rules).
8. **Nudity-detection model** for view-once photos at `app/assets/models/nsfw.tflite`,
   listed under `assets` in `app/pubspec.yaml`. Without it, photos can't be sent.
9. **Payouts for creator tips**: a payout provider with KYC. Tips are held for
   120 days before they could be paid (see docs/security/report.md, V66).
10. **Verification reviewers** for the admin dashboard's Verification tab.
11. **A real phone test** of voice filters, translation, photos and watching
    together before their flags go on: none of them could run on the build machine.

## Feature flags

The features added on December 29, 2026, all off until you switch them on:
25 games under `icebreakers` (each also has its own `game_<name>` flag;
`game_rewards` pays coins for the 10 server-checked ones), `themes_skins`,
`voice_filters`, `timed_events`, `reconnect`, `boost`, `group_rooms`,
`voice_rooms`, `creator_rooms`, `watch_together`, `view_once_photos`,
`live_translation`, `karma_score`, `verified_badge` and `plus_subscription`.

Every feature in the plan is a row in `feature_flags`, seeded by the migrations.
Phase 1 features are on; everything else starts off. Switch them on from the
admin dashboard, by tier (free, plus, coins), rollout percentage, region,
karma, or verified users only. The app reads them from `GET /v1/config`.
