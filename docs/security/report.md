# Tapri security review

December 2026. I attacked my own copy of Tapri the way an outsider would: the
Rust server, the Flutter app, the LiveKit setup and the deploy files. Every
attack ran against local copies on a cloud test machine (Postgres, the server
with the dev SMS provider, fake LiveKit and Play services). Nothing touched a
live service, and no real keys were used.

Each finding below has a severity, what an attacker could do, what changed,
and the test that now proves the fix. Server tests live in
`server/tests/security.rs` (16 attack tests) and as unit tests next to the
code. App tests live in `app/test/security_test.dart` and
`app/test/app_flow_test.dart`.

Severity scale: **High** means account takeover, money or large-scale abuse.
**Medium** means one user or the business can be harmed, or a paid limit
skipped. **Low** means hardening or small leaks.

## Results at a glance

| Severity | Found | Fixed | Left as known risks |
|---|---|---|---|
| High | 5 | 5 | 0 |
| Medium | 12 | 12 | 0 |
| Low | 11 | 11 | 10 smaller risks, listed at the end |

All server tests pass (38 unit, 11 API, 5 billing, 16 attack). All app tests
pass (44, with 2 skipped integration tests that need a live server).

## Findings

### Sign-in and accounts

**V1. A typo in APP_ENV turned on dev mode in production. High.**
Any value other than `prod`, for example `production` or `Prod`, ran the server
in dev mode, where every sign-in code is `123456`. Anyone could then sign in as
any phone number.
Fix: the server now refuses to start unless `APP_ENV` is exactly `dev`, `test`
or `prod`, and `OTP_PROVIDER` is `dev` or `msg91`. The dev code only works in
dev and test. Prod also refuses to start without the MSG91 keys or with the
sample LiveKit key `devkey`.
Tests: `a_misspelt_app_env_refuses_to_start`, `prod_needs_the_sms_keys`,
`dev_shortcuts_only_in_dev_and_tests` (server/src/config.rs).

**V2. Guessing sign-in codes in parallel. High.**
The 5-try limit was read and written in separate steps. Sending 60 wrong codes
at once gave 60 guesses instead of 5. With enough parallel requests a 6-digit
code could be guessed, which means account takeover.
Fix: one atomic database update counts the try and checks the limit together.
There is also a daily cap of 20 tries per number.
Test: `parallel_wrong_codes_get_five_tries_in_all`. Re-attack: 60 parallel
wrong codes now give 5 "bad code" answers and 55 "too many tries", and the right
code is then refused.

**V3. Asking for a new code reset the try counter. High.**
An attacker could guess 5 times, ask for a new code, and guess 5 more, without
end.
Fix: a resend inside the same 15-minute window keeps the try count. Tries also
have the daily cap from V2.
Test: `parallel_wrong_codes_get_five_tries_in_all`.

**V4. One code could sign in twice at the same moment. Medium.**
Two requests with the same right code at once both got a session.
Fix: the code is used up by an update that only succeeds once.
Test: `a_code_works_once_even_in_parallel`.

**V5. Text-message bombing and SMS bills. High.**
Limits were per phone number only, and the window check could be raced. One
attacker could send sign-in texts to thousands of numbers, which harasses
strangers and runs up the MSG91 bill.
Fix: 3 codes per number per 15 minutes and 10 per day, checked atomically;
10 code requests and 30 code checks per hour per IP address; and a cap on texts
for the whole server (`OTP_GLOBAL_PER_MIN`, 300 by default). The web pages for
account deletion and grievances have their own per-IP limits.
Tests: `one_number_gets_three_codes_per_window_even_in_parallel`,
`one_address_cant_spray_codes_at_many_numbers`,
`web_delete_page_limits_codes_per_address`.

The per-IP limits read the client's address from `X-Forwarded-For` only when
`TRUST_PROXY=true`, and then only the last entry, which the proxy itself adds.
Otherwise anyone could fake an address per request. Test:
`only_the_last_forwarded_entry_counts_and_only_behind_our_proxy`.

**V6. The admin token could be guessed without limit. Medium.**
Fix: 10 wrong tokens from one address in 15 minutes locks that address out for
the rest of the window (HTTP 429). Re-attack: 10 answers of 401, then 429.
Test: `guessing_the_admin_token_locks_the_address_out`.

### Moderation

**V7. One false report paused any user. High.**
A single report, for any reason, paused the reported person's account. Anyone
could knock other users off the app with one tap each.
Fix: a report pauses the account at once only for nudity, sexual content or
someone under 18. Otherwise the account is paused when 2 different people
report it within 24 hours. A paused or banned reporter's reports don't count.
Each person can file 10 reports a day.
Test: `one_grudge_report_doesnt_pause_anyone`.

**V17. An under-18 ban didn't cover the phone. Medium.**
A person banned for being under 18 could make a new account on the same phone.
Fix: the ban now also bans every device the account used.
Test: `an_under_18_ban_covers_the_phone_too`.

**V18. The admin page labelled the reported person's messages wrongly. Medium.**
The review page checked for the wrong label, so it could show the reported
person's messages as the reporter's. A moderator could ban the wrong person.
Fix: the label check is corrected, and the page now says the transcript is as
sent by the reporter's phone and not checked by the server (see accepted risk
A2).

**V19. A report didn't end the chat record. Low.**
After a report the chat stayed open in the server's log, so the free "leave
after report" rule could not see it had ended.
Fix: a report with a room ends that chat's record, with "report" as the reason.
Test: `leaving_after_a_report_is_free_but_only_after_a_real_report`.

**V21. Grievance and report forms had no caps. Low.**
Fix: 5 in-app grievances per hour per user, 5 web grievances per hour per IP,
and the 10 reports a day from V7.

### Paid limits and coins

**V8. The daily skip limit could be skipped. Medium.**
Ending a chat with the reason "left", or claiming the other person had left,
cost nothing. Free users could skip without limit, which removes the main
reason to buy Plus.
Fix: whoever ends a live chat first uses a skip, whatever reason the app sends.
When the app says the other person left, the server asks LiveKit whether they
are still in the room: if they are, the caller pays; if not, the person who
left pays. Leaving right after a real report or block is free, and the server
checks that the report or block exists.
Tests: `ending_a_live_chat_any_way_uses_a_skip`,
`leaving_after_a_report_is_free_but_only_after_a_real_report`.

**V9. Rewarded skips could be claimed without watching an ad. Medium.**
The app simply told the server "I watched an ad", and parallel claims could
pass the daily cap.
Fix: claims are atomic and slowed to one per 20 seconds. The server now also
takes AdMob's signed server-side verification callback at
`/v1/rewards/admob-ssv`: it checks Google's signature and never grants the same
ad view twice. With `REWARDED_SSV_REQUIRED=true`, only that callback grants
skips. Tests: `rewarded_claims_are_slowed_and_capped`,
`with_ssv_only_googles_signed_callback_grants_skips`,
`accepts_googles_signature_and_rejects_changes`.

**V25. The rewarded ad didn't say which account watched it. Low.**
Without a user id, Google's callback couldn't be tied to an account.
Fix: the app sets the account tag as the ad's server-side verification user id.
Test: `V25: rewarded ads carry the account tag for the signed callback`.

**V10. The daily streak could be claimed many times at once. Medium.**
Parallel requests each got the day's coins.
Fix: one transaction with an update that only succeeds once a day.
Test: `the_daily_streak_pays_once_even_in_parallel`. Re-attack: 1 of 20
parallel claims paid.

**V11. The same purchase could be processed twice at once. Medium.**
Two requests with the same Play purchase token both passed the "already used"
check. The second failed with a server error, and the grant and the token
record were written separately, so a grant could land without its record.
Fix: the token is recorded first, in the same transaction as the grant; a
repeat gets "already used".
Test: `a_purchase_token_grants_once_even_in_parallel`.

**V12. A purchase token could hold "..". Low.**
The token goes into the Play API address. Fix: tokens with `..`, slashes or
over 512 characters are refused. Test: `segments` (server/src/billing.rs).

### Calls (LiveKit)

**V13. Call tokens allowed more than the chat needed. Medium.**
A voice-chat token could also publish video and share the screen, and a
text-chat token could publish audio and video. Any token could change its own
name and details shown to the other person.
Fix: text tokens publish nothing (messages only), voice tokens publish the
microphone only, video tokens the microphone and camera only. Changing your own
details is off.
Tests: `join_token_grants_one_room_data_only`,
`voice_and_video_tokens_only_allow_their_own_tracks`.

**V14. LiveKit made rooms on demand. Low.**
Fix: `auto_create: false` in deploy/livekit.yaml, so only the server makes
rooms, and in prod a match fails cleanly if LiveKit can't make the room.

### What people type

**V15. Nicknames and regions could carry phone numbers or pose as staff.
Medium.**
The chat filter didn't cover profile fields, so "Call 98765 43210" worked as a
region, and "Tapri Support" as a nickname.
Fix: the region is checked like a message and limited to letters and simple
punctuation. Nicknames can't contain tapri, admin, support, moderator,
official, staff, helpdesk or buddy, even with spaces or symbols in between.
Tests: `profile_fields_refuse_contact_details_and_staff_names`, `nicknames`,
`regions`.

**V16. Digits in other scripts got past the number filter. Low.**
Devanagari and other non-Latin digits were not counted as digits.
Fix: the server counts every kind of digit. Test:
`filter_catches_contact_details_and_abuse`.

**V24. Received messages were never checked. Medium.**
The filter ran only on the sender's phone. A modified app could send phone
numbers, links or abuse straight to the other person.
Fix: the app checks every message it receives and shows "Message hidden" in its
place. A report still carries the real text, so moderators see what was sent.
Tests: `V24: messages that skip the sender filter are hidden on arrival, but
reports keep them`, and the widget test `blocking tells the server it was a
block, and a hidden number stays hidden`.

**V20. Buddy chat text had no length cap. Low.**
Fix: 1000 characters per turn.

### The server and the app

**V22. The rate limiter's memory could grow without end. Low.**
Fix: it clears old entries once it holds over 50,000 keys.

**V23. Plain-text errors and missing safety headers. Low.**
A malformed request got a plain-text error that showed internal type names,
and the web pages had no browser safety headers.
Fix: every bad request body gets a JSON "bad_body" error. All responses carry
`X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy` and
`Cache-Control: no-store`, and pages get a Content-Security-Policy.
Test: `bad_bodies_get_json_errors_and_pages_get_safety_headers`.

**V26. A release build could talk to the server over plain http. Medium.**
Sign-in codes and sessions would then travel unencrypted. The Android config
already blocks cleartext, but the address was never checked.
Fix: a release build refuses to start with an `API_URL` that isn't https.
Test: `V26: a release build refuses a plain-http server`.

**V27. Blocking someone used up a skip. Low.**
The app sent "left" when blocking, so the free "leave after block" rule never
applied. Fix: the app sends "block". Test: the widget test in V24.

**V28. A dependency had a timing advisory. Low.**
`crypto-bigint` 0.5 (RUSTSEC-2026-0387), pulled in by `p256`, which checks
AdMob signatures. Checking a signature uses only public keys, so this wasn't
exploitable here, but `p256` is now on 0.14, which uses the fixed version.

## Dependencies

`cargo audit` on the server, after the fixes:

- No vulnerabilities in code that is built.
- `libsqlite3-sys` (RUSTSEC-2026-0459) and `rsa` (RUSTSEC-2023-0071) appear in
  Cargo.lock only because sqlx's macro crate names its SQLite and MySQL
  drivers. Tapri builds only the Postgres driver, so neither is compiled
  (`cargo tree -i libsqlite3-sys --target all` prints nothing). They're listed
  in `server/.cargo/audit.toml` with that reason.
- `chrono` is marked unmaintained (RUSTSEC-2026-0543), a warning with no fix
  yet. Worth watching; nothing to do now.

`flutter pub outdated` on the app: all direct packages are current except
`cupertino_icons` (a new major version, icons only). A few packages that come
in through `livekit_client` (`flutter_webrtc`, `livekit_ffi`, `xml`) are
behind; they move when `livekit_client` updates. Dart has no advisory checker
like `cargo audit`, so check `livekit_client` releases before each app release.

## Secrets

I searched every file in the repo for keys, passwords and tokens, and for
keystores, `.env` files, Play service-account files and `google-services.json`.
None are committed. `deploy/.env.example` holds only `CHANGE_ME` placeholders,
and prod refuses to start while any remain. The app has no secrets in it: the
AdMob ids in `app/lib/config.dart` are Google's public test ids. I couldn't
build an APK here, so the APK itself wasn't scanned.

## Android

- Cleartext traffic is off in the main manifest and in the network security
  config, which trusts the system's certificates only. Only debug builds allow
  http, for the emulator.
- `allowBackup` is off, so app data, including the session, isn't copied to
  backups.
- Only the launcher screen is exported, which Android needs. I couldn't check
  the merged manifest from the plugins without an APK build.

## Accepted risks

These are known and left as they are, with the reason.

- **A1. Admin guesses spread across many addresses.** The lockout is per
  address. In prod the admin token must be long and random (24+ characters);
  the server refuses to start in prod with a shorter or sample token.
- **A2. Report transcripts come from the reporter's phone.** Messages never
  reach the server, so it can't check them. A reporter with a modified app
  could make up a transcript. The admin page says so. Moderators should weigh
  the reporter's history.
- **A3. No certificate pinning.** Pinning breaks the app whenever a certificate
  is renewed. The app uses https with the system's trusted certificates only.
- **A4. Session stored in app-private storage, not the Android keystore.** It
  can't be read by other apps, isn't backed up, and can be revoked from the
  server (signing out everywhere). Moving it to the keystore is a later step.
- **A5. The device id is made by the app.** A modified app can change it, so
  device bans and the 3-accounts-per-device limit slow abusers down but don't
  stop a determined one. The phone-number limits do most of the work.
- **A6. Gifts are only shown on screen.** A modified app can show a gift it
  didn't pay for. No coins move without the server, so nobody loses money.
- **A7. Anyone can learn whether a number is banned** by trying to sign in.
  Low risk; the answer helps real users understand a ban.
- **A8. A dropped connection uses a skip** if the other person is still in the
  room. That's the price of stopping V8.
- **A9. CORS allows every origin.** The API uses bearer tokens, not cookies, so
  another website can't act as a signed-in user.
- **A10. `livekit/livekit-server:latest` in docker-compose.** Pin a version
  before launch so an update can't change behaviour without you knowing.

## What you need to set before launch

1. `APP_ENV=prod` and real values for every `CHANGE_ME` in `deploy/.env`.
2. `TRUST_PROXY=true` only when the server is behind Caddy or another proxy
   that sets `X-Forwarded-For`. Leave it false on a bare server.
3. MSG91 keys and an approved DLT template, with `OTP_PROVIDER=msg91`.
4. Your own LiveKit key and secret (not `devkey`), with `auto_create` left off.
5. In the AdMob console, set the rewarded ad's server-side verification URL to
   `https://your-domain/v1/rewards/admob-ssv`, then set
   `REWARDED_SSV_REQUIRED=true`.
6. A release `API_URL` that starts with https.
