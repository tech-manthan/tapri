# Tapri security review

Four rounds. Round 1 (V1 to V28) is below; round 2 (V29 to V49) chained
problems together; round 3 (V50 to V64) was a full assessment of the server,
the app, the deploy files and the running stack, with a threat model in
[threat-model.md](threat-model.md); round 4 (V65 to V70) covers the features
added on December 29, 2026: games, the store, rooms, tips, photos,
verification, reconnect, events, translation and watching together.

## Round 1

December 18, 2026. I attacked my own copy of Tapri the way an outsider would: the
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

## Round 2

December 19, 2026. A second attack, as a more patient attacker: chaining small
gaps, rotating addresses, racing requests, faking what the app sends, and
fuzzing every endpoint with odd JSON. Same setup as round 1: my own copy on the
cloud test machine, fake LiveKit, fake Play and fake AdMob keys, nothing live.

Five of the attacks below worked against the running server before the fix
and failed when re-run after it (scripts kept outside the repo): V29, V32,
V38, V39 and V45. The rest were found by reading the code and proven in tests.

| Severity | Found | Fixed | Left as known risks |
|---|---|---|---|
| High | 3 | 3 | 0 |
| Medium | 9 | 9 | 0 |
| Low | 9 | 9 | 6 smaller risks, listed below |

Tests after round 2: server 43 unit, 11 API, 5 billing and 35 attack tests
(19 new, named `r2_...` in `server/tests/security.rs`); app 46 (2 new in
`app/test/security_test.dart`). All pass.

### Skips and chats

**V29. Never pressing Skip meant never using a skip. High.**
The skip charge only happened on "leave". A modified app could just ask for a
new match while the old chat was still open. Live: six matches in a row, still
20 skips left, and six chats left open forever.
Fix: starting a new match ends the live one, and that counts as leaving it. A
match that was found while you weren't looking is handed to you instead of
being dropped, and cancelling closes it so the other person isn't left in an
empty room. Tests: `r2_starting_a_new_match_without_leaving_still_uses_a_skip`,
`r2_a_match_found_while_away_is_handed_over_or_closed`.

**V30. My round 1 skip fix charged the wrong person. Medium.**
When someone skipped, their phone said goodbye but stayed in the room for a
moment. If the other phone's "they left" reached the server first, the server
saw the skipper still there and charged the person left behind. A modified app
could do this on purpose: send a goodbye, stay connected, and make the other
person pay.
Fix: the app now hangs up straight after the goodbye. On "they left" the server
waits up to 3 seconds for it to come true. If the other person is still there
after that, nobody pays, until the same person has been part of 3 such
disputes in a day; then they pay. Tests:
`r2_the_one_who_skips_pays_not_the_one_left_behind`,
`r2_a_false_they_left_stops_being_free`,
`R2: leaving hangs up straight after the goodbye`.

**V31. Someone who never joined the room made the other person pay. Medium.**
A modified app could take a match (and see the other profile) without ever
connecting. The other person waited, pressed Skip and lost a skip.
Fix: skipping someone who isn't in the room costs you nothing. If they still
haven't turned up after 20 seconds, it's their skip. Tests:
`r2_someone_who_never_turns_up_pays_for_it`,
`r2_a_no_show_after_the_grace_time_is_the_no_shows_skip`.

### Getting around moderation

**V32. Deleting the account escaped a pause. High.**
An account paused for a nudity report could be deleted from the app, and the
same number could sign up again at once with a clean, active account. Live:
paused, deleted, signed up again and matched within seconds. Deleting also
reset the accounts-per-phone count and the day's skips.
Fix: if a report is open or the account is paused, deleting bans the number
and its phones for 30 days. Any deletion keeps the number from making a new
account for 24 hours. The phone ids stay, so the accounts-per-phone limit
holds. Only the keyed hash of the number is kept, for 30 days at most.
Tests: `r2_deleting_the_account_doesnt_escape_a_pause`,
`r2_deleting_and_rejoining_doesnt_reset_todays_skips`.

**V33. A throwaway account could pause anyone. High.**
Round 1 kept "one severe report pauses at once". A minutes-old account could
report "nudity" with a made-up transcript and take the other person off the
app. Two numbers on one phone counted as two different reporters.
Fix: one severe report pauses at once only from an account older than a day
whose reports haven't been thrown out in the last 30 days. Otherwise the report
goes to the front of the moderation queue. For the two-reporter rule, accounts
on the same phone count once, and at least one of them must have that standing.
Test: `r2_a_brand_new_account_cant_pause_anyone_with_one_report`.

**V34. A new account on the same phone got round a block. Medium.**
Blocks were per account. Someone you blocked could make a second account on
the same phone and be matched with you again.
Fix: a block covers every account on the blocked person's phones.
Test: `r2_a_block_covers_new_accounts_on_the_same_phone`.

**V35. Paused accounts could still reach friends. Low.**
Fix: a paused account can't open friend chats or send friend requests.
Test: `r2_paused_accounts_cant_reach_friends`.

**V36. Bans and pauses didn't end live chats. Low.**
Fix: a ban, a pause or an account deletion ends every chat the person is in.
Test: `r2_a_ban_ends_the_chat_theyre_in`.

**V37. Blocking or unfriending left the private room open. Low.**
A friend room stayed up, and a token from the last few minutes could rejoin it.
Fix: blocking or unfriending takes the shared room down. Test: in
`r2_paused_accounts_cant_reach_friends`.

### Sign-in

**V38. A new IPv6 address per request reset the per-address limits. Medium.**
A cheap server gets a whole /64 of IPv6 addresses, which is 2^64 of them. Live:
40 codes sent from one /64, against a limit of 10.
Fix: IPv6 addresses count per /64. Tests:
`r2_a_new_ipv6_address_per_request_doesnt_reset_the_limit`,
`ipv6_counts_per_slash_64`.

**V39. Parallel sign-ups beat the 3-accounts-per-phone limit. Medium.**
Live: 6 accounts made on one phone at once.
Fix: sign-ups on one phone take turns. Test:
`r2_parallel_sign_ups_on_one_phone_stop_at_the_limit`.

**V40. Guessing codes spread across many numbers. Medium.**
The per-number limits hold, but an attacker can ask for codes for many numbers
and guess a few times on each. With 5 tries per code and 20 a day, spending the
whole default text budget could take over a few accounts a day.
Fix: 3 tries per code and 10 a day per number. The server sends at most 60
texts a minute and 20,000 a day by default (`OTP_GLOBAL_PER_MIN`,
`OTP_GLOBAL_PER_DAY`), which also caps the SMS bill. What's left is under one
account a week even if an attacker uses the whole budget, and doing that would
also stop real sign-ups, so you'd notice. See B1.
Tests: `parallel_wrong_codes_get_three_tries_in_all`,
`r2_the_server_wide_daily_text_cap_holds`.

**V41. The birth date could be written twice at once. Low.**
Two requests at the same moment could both see "no date yet".
Fix: the row is locked while the date is checked and written.
Test: `r2_the_birth_date_is_written_once_even_in_parallel`.

### Money

**V42. AdMob callbacks from other apps' ads were accepted. Medium.**
Google signs reward callbacks for every app on AdMob. Someone could point a
rewarded ad in their own app at Tapri's callback address with their Tapri
account as the user, and get skips without watching Tapri's ads.
Fix: a callback counts only for Tapri's own ad unit (`ADMOB_SSV_AD_UNIT`).
Prod won't start with server-side checks on and no ad unit set.
Tests: `r2_ad_rewards_from_someone_elses_ad_unit_are_refused`,
`only_our_ad_unit_counts`.

**V43. Junk callbacks made the server fetch Google's keys every time. Low.**
Fix: Google's key file is fetched again at most every 10 minutes. Test:
`unknown_key_ids_dont_make_us_fetch_googles_keys_each_time`.

**V44. Refunds kept Plus and coins, and renewals were refused. Medium.**
Someone could buy coins, spend them, and get a refund from Google, keeping
what they bought. Separately, a renewed subscription keeps its purchase token,
so the app's check after a renewal was refused as "already used" and Plus
would have stopped after the first month for paying users.
Fix: every hour the server asks Google which purchases were refunded or
charged back, ends Plus at once and takes back the coins (never below zero;
coins already spent are logged). The buyer can check their own subscription
token again to extend Plus; nobody else can.
Tests: `r2_refunded_purchases_are_taken_back`, and the renewal step in
`admin_flags_and_paid_features`.

### The server and the app

**V45. NUL characters caused server errors. Low.**
Fuzzing every endpoint found 3 that returned errors from the database on text
with a NUL character. Nothing leaked, but it was noise in the logs and an easy
way to make errors. Live after the fix: no server errors across the fuzz run.
Fix: request bodies and form fields with NUL are refused up front.
Test: `r2_nul_characters_get_a_clean_error_not_a_crash`.

**V46. Friends list kept absent friends in the queue. Low.**
Checking whether a friend was waiting counted as them still being there, so a
friend who had closed the app could be matched with strangers who then sat in
an empty room. Fix: the check only looks. Test:
`looking_at_the_queue_doesnt_keep_someone_in_it`.

**V47. No time limit on requests. Low.**
Fix: a request taking over 20 seconds is ended. This is a setting, so there's
no separate test.

**V48. One secret could be reused for two jobs. Low.**
Fix: prod won't start if the session, phone, admin and LiveKit secrets aren't
all different. Test: `prod_refuses_one_secret_for_two_jobs`.

**V49. Chats and video calls could be screenshotted and recorded. Medium.**
A stranger's face or messages could be captured and shared without them knowing.
Fix: the Android app blocks screenshots and screen recording, and shows blank
in the recent-apps list. Test: `R2: Android blocks screenshots and screen
recording of chats` checks the setting is in place. I couldn't run it on a
phone here.

### Checked and found fine

- **SQL injection:** every query uses bound values; none is built from input.
- **Admin page and web pages:** every value from users is escaped, including
  report transcripts, nicknames and grievance text.
- **Reaching other people's things by id:** reports need a real match,
  blocks, friends and leave only touch your own rows, and friend rooms need a
  friendship. Admin routes all need the admin token.
- **Session tokens:** signed with HS256 only; a LiveKit token can't be used as
  a session and the other way round.
- **LiveKit:** tokens are for one room, for 5 minutes, two people at most, and
  only the tracks of that chat type.
- **Chat packets:** the app drops packets over 8 KB, cuts messages at 1,000
  characters, ignores unknown gifts and limits gift lines to one every 2 s.
- **Coins and gifts:** spending is one atomic update with the balance check.

### Round 2 known risks

- **B1. Code guessing at scale.** V40 makes it slow, not impossible. Google
  Play Integrity on the sign-in screen would stop scripted sign-ups; it needs
  your Play Console.
- **B2. Disputed endings.** Each person gets up to 3 "we can't tell who's
  lying" chat endings a day without paying a skip.
- **B3. Quick skips of a no-show.** If you skip within 20 seconds, the person
  who never joined doesn't pay. They do see your nickname and interests, as
  any match does.
- **B4. The web delete page can be made to send codes from visitors'
  browsers** by another site. The per-number limits still hold, and the code
  is needed to delete anything.
- **B5. Recycled phone numbers.** Whoever gets a number that used to be a
  Tapri user's can sign in to that account. Indian carriers reissue numbers
  after a few months of no use.
- **B6. Screenshots on rooted phones,** or a second camera, can still capture
  a chat. Blocking them in the app is what's possible.

## Round 3

December 19, 2026. A structured assessment rather than spot checks:

1. A threat model first ([threat-model.md](threat-model.md)): assets, six kinds
   of attacker, trust boundaries, and a mapping to OWASP ASVS 4.0 level 2 and
   MASVS 2.
2. Every server and app source file read line by line.
3. Tools: `cargo audit`, `cargo deny`, clippy with pedantic and restriction
   lints, property tests over every parser (24,000 cases), 40,000 random
   packets and strings at the app, and `gitleaks` over the whole git history
   and the working tree.
4. The real Docker stack started on the test machine (Postgres, Redis,
   LiveKit, Caddy and the server) and attacked from outside, then rebuilt and
   attacked again.
5. A real LiveKit server attacked with the tokens Tapri hands out.
6. Floods against the local copy: 3,000 slow connections, a 5 MB body, JSON
   nested 100,000 deep, parallel request races.

| Severity | Found | Fixed |
|---|---|---|
| Critical | 2 | 2 |
| High | 2 | 2 |
| Medium | 5 | 5 |
| Low | 6 | 6 |

Tests after round 3: server 45 unit, 11 API, 5 billing, 6 deploy-file, 8
property and 40 attack tests (5 new `r3_...`); app 50. All pass.

### The deploy

**V50. The database was open to the internet with the password "chat".
Critical.**
`docker-compose.yml` published Postgres on every network address, and the
password defaulted to `chat`. Docker opens published ports past ufw, the
usual Ubuntu firewall. On a server, anyone could have read every account, report
transcript and match. Live: I logged in to the running stack's database from
outside the containers with `chat` / `chat`.
Fix: Postgres has no published port, and the stack won't start without a
`POSTGRES_PASSWORD`. Tests: `only_caddy_and_livekit_media_face_the_internet`,
`no_default_database_password` (`server/tests/deploy.rs`).

**V51. Redis was open to the internet with no password. Critical.**
Live: from outside, Redis answered `CONFIG GET` and `CLIENT LIST`, which is
enough for well-known ways to take over the machine.
Fix: Redis is gone. One LiveKit node doesn't need it. Test:
`only_caddy_and_livekit_media_face_the_internet`.

**V52. LiveKit's secret was in the public repo. High.**
`deploy/livekit.yaml` held the key and secret, and the repo is public. If the
file wasn't edited before launch, anyone could make their own tokens. Live,
against a real LiveKit with that secret, I listed every room, saw who was in
each one. The same secret can remove people from rooms and join any room with
a free seat.
Fix: LiveKit now reads its key from `LIVEKIT_KEYS`, filled from `deploy/.env`,
the same key the server signs with and the one prod refuses to leave as a
placeholder. Re-attack: a token made with the old secret gets "invalid API
key". Test: `livekit_secrets_stay_out_of_the_repo`.

**V53. The deploy had no HTTPS. High.**
The server (8080) and LiveKit (7880) were published as plain HTTP and WS. The
docs mentioned Caddy, but there was none. Sign-in codes and sessions would
have crossed the internet unencrypted unless you added a proxy yourself.
Fix: Caddy now sits in front with automatic certificates, HSTS and its own
header and body limits. Only ports 80, 443, 7881 and LiveKit's UDP range are
published. Re-attack: the full chat works over `wss://` through Caddy, and a
made-up `X-Forwarded-For` still runs into the per-address limit after 10
codes. Test: `caddy_sets_the_forwarded_address_and_header_deadlines`.

**V54. Slow connections could be held open forever. Medium.**
Neither the server nor Caddy's plain-HTTP redirect had a deadline for request
headers. Live, before: 3,000 connections trickling headers were all still open
after 16 seconds, with no end in sight; enough of them use up the server's
file handles and stop it. After: none of 3,000 were left on the server after
16 seconds, and none of 300 on each of Caddy's two ports after 15.
Fix: the server has its own accept loop with a 10-second header deadline, a
cap of 10,000 connections and 64 per address when it faces the internet
directly; Caddy has 10-second header deadlines on both ports. Tests:
`slow_headers_are_cut_off`, `one_address_cant_hold_every_connection`.

**V55. Release APKs fell back to the public debug key. Medium.**
Without `key.properties`, a release build was quietly signed with Android's
debug key, which anyone can use. Someone could then ship a look-alike update
that installs over it for anyone who sideloaded.
Fix: release builds now stop with an error unless a real key is set
(`-PallowDebugSigning=true` for a local test only). Test: `R3: release builds
refuse the public debug signing key`. I couldn't run Gradle here.

**V56. LiveKit logged who met whom, with their network addresses. Medium.**
At its default log level LiveKit wrote both people's ids and their IP
addresses on every join, and Docker kept logs forever. That's a second,
unmanaged copy of the match record, with more in it, outside the 90-day rule.
I checked the logs: no message text was in them.
Fix: LiveKit logs warnings only, and every container's logs rotate at 3 × 10
MB. Tests: `livekit_secrets_stay_out_of_the_repo`, `logs_dont_grow_forever`.

**V58. The server ran as root with a writable disk. Low.**
Fix: a normal user, a read-only filesystem, no Linux capabilities, no
privilege escalation. Checked in the running stack (`uid=10001`, writes
refused). Test: `the_server_runs_as_a_normal_user_in_a_locked_box`.

### Privacy

**V57. The privacy page didn't match what's kept. Medium.**
It said Tapri keeps "a scrambled form of your number" and your birth year.
In fact the number and the full date of birth are stored encrypted, phone ids
and a hash of the number outlive deletion (round 2), and a report nobody
handled kept its transcript forever.
Fix: the page now lists what is kept and for how long, and transcripts are
deleted after 30 days even if a report is never handled. Tests:
`r3_the_privacy_page_says_what_is_really_kept`,
`r3_report_transcripts_are_gone_after_30_days_even_if_unhandled`.

What I confirmed is not stored: chat text appears nowhere on the server, in
Postgres, in the server's logs, in LiveKit's logs or in Redis (checked on the
running stack after a chat). The app has no crash reporter. LiveKit doesn't
record (no egress configured).

**V60. Database errors could log the values they failed on. Low.**
Postgres error text can quote the row, such as a purchase token or device id.
Fix: only the error code, constraint and kind are logged. No separate test.

### Moderation

**V64. Nothing recorded what the admin dashboard did. Medium.**
With one shared admin token, there was no way to see who read transcripts,
banned someone or changed a flag, or from where.
Fix: reading reports or grievances, resolving reports, unbanning and flag
changes each write a line with the time and address to `admin_audit`. Test:
`r3_every_moderator_action_is_logged_with_where_it_came_from`.

**V61. Parallel reports beat the 10-a-day cap. Low.**
Live in a test: 12 reports sent at the same moment all got in.
Fix: the cap is also kept in memory, where checking and counting is one step.
Test: `r3_parallel_reports_cant_pass_the_daily_cap`.

### Server and app

**V59. Calls to LiveKit, MSG91 and Google had no time limit. Low.**
One slow service would have held requests open and used up the database pool.
Fix: 5-second connect and 10-second total limits. No separate test.

**V62. A typo in a flag's settings could hand out coins. Low.**
A negative boost price added coins, and a huge reward setting could overflow.
Fix: every number read from flag settings is kept in range. Test:
`r3_a_mistyped_negative_boost_price_doesnt_hand_out_coins`.

**V63. My round 2 hang-up could look like the other person leaving. Low.**
Hanging up fires LiveKit's "disconnected" event, which the app could take for
the other person going and report as such.
Fix: the chat ends before the hang-up. Test: `R3: our own hang-up is not
taken for the other person leaving` (it fails on the round 2 order).

### Tools that found nothing

- `gitleaks` over all 8 commits and the working tree: no secrets in git. Five
  hits were PEM headers inside Flutter's build cache, which isn't committed.
- `cargo deny`: advisories, sources (crates.io only) and licences all pass.
  `cargo audit`: nothing that's built.
- Property tests: no input crashed a parser or broke a promise (phones,
  nicknames, regions, tags, the text filter, X-Forwarded-For, ad callbacks,
  Google's key file). The app's packet decoder and filter survived 40,000
  random inputs.
- Clippy pedantic and restriction lints: no reachable panics from input; the
  risky casts were in flag settings (V62).
- Fuzzing every endpoint with odd JSON: no server errors (V45 still holds).
- A 5 MB body is refused; JSON nested 100,000 deep gets a clean 422.

### Coverage

| Area | How it was tested | Result | Not covered here, and why |
|---|---|---|---|
| Sign-in and codes | Code review, parallel scripts, address rotation, property tests | Held (rounds 1-3) | Real MSG91: needs your account |
| Sessions and admin auth | Code review, token tampering, lockout tests | Held | — |
| Access to other people's data | Every route read; cross-user calls in tests | Held | — |
| Matching, skips, limits | Concurrent scripts, a real LiveKit for presence | Held after V29-V31 | — |
| Coins, Plus, refunds | Race tests, fake Play verifier | Held after V44, V62 | Real Google Play: needs your Play Console |
| Ad rewards | Signed callbacks with test keys | Held after V42 | Real AdMob callbacks: needs your AdMob account |
| Moderation and reports | Throwaway accounts, same-phone reporters, races | Held after V33, V61, V64 | — |
| Input handling | Fuzzing every endpoint, property tests, NUL, nesting | Held | — |
| LiveKit tokens and rooms | A real LiveKit server in Docker, Python client | Held; secret moved (V52) | Media over UDP and TURN, LiveKit's own resilience |
| Deploy and network | The real stack in Docker, attacked from outside | Fixed V50-V54, V56, V58 | A real VPS firewall and DNS; the server image build (the test machine's Docker can't reach Debian or crates.io, so the image was built from the same binary) |
| Floods | 3,000 slow connections, big and deep bodies | Fixed V54 | Traffic from many machines at once; bandwidth floods |
| Secrets | gitleaks on history and tree, manual search | None in git | The built APK (no Android SDK here) |
| Android app | Code and config review, Flutter tests | Fixed V55, V63 | Decompiling a real APK, the merged manifest from plugins, screenshot blocking on a device, storage on a rooted phone |
| Privacy | Database, logs, LiveKit logs and Redis checked after a chat | No chat text anywhere; V56, V57 fixed | The DPDP and IT Rules fit: needs your lawyer |
| Dependencies | cargo audit, cargo deny, flutter pub outdated | Clean | Dart has no advisory database to check against |

### Blind spots that remain

- **No real phone.** Everything Android was checked from the code and config.
  Nothing here ran on a device, and no APK was built or decompiled.
- **No real third-party services.** MSG91, Google Play, AdMob and Google's
  signing keys were all stand-ins.
- **One machine.** Large floods from many sources, and UDP media floods at
  LiveKit, can't be simulated here; a host firewall and a provider's DDoS
  protection cover those.
- **No hosted code scanner.** Semgrep's rule registry is blocked from the test
  machine, so static analysis was clippy, the audit tools and reading.
- **People.** A moderator with the admin token can still do anything the
  dashboard allows; the audit log only records it (C1 in the threat model).

## Round 4

December 29, 2026. Every feature added in this build was attacked the way the
earlier rounds attacked the core: line-by-line reading of the new server
routes and app code, hostile tests against the local server, random-input
tests on every new packet type, and a look at where each new thing could leak
data or turn into money. All new features are off by default.

| Severity | Found | Fixed |
|---|---|---|
| High | 2 | 2 |
| Medium | 2 | 2 |
| Low | 2 | 2 |

### Money

**V65. Coins won for free could be tipped to a creator. High.**
Coins come from purchases, but also from coin games, streaks and karma. Tips
in creator rooms become creator earnings, which are meant to be paid out one
day. Two accounts could play each other for coins every day, and a farm of
accounts could tip one "creator" account: free coins in, real money out.
Fix: a new `tippable_coins` balance holds only coins bought from Google Play.
Tips can only use those; spending coins anywhere else lowers it with them (a
database trigger keeps it at or below the balance). Free coins still buy
skins, filters and boosts. Test: `free_coins_cant_be_tipped_and_spending_lowers_what_can`.

**V66. Bought coins could be tipped, then refunded. High.**
Buy coins, tip them to your own creator account, ask Google Play for a refund.
The refund sweep took back what was left of the coins, but the tip had
already moved to the creator's earnings.
Fix: every tip now waits 120 days (`tips.hold_until`, Google Play's longest
refund window) before it could count towards a payout, and a refund marks the
buyer's tips of the last 120 days as `disputed`. Payouts aren't built yet;
whatever pays them out must only pay tips past `hold_until` and not disputed.
Test: the same test checks the hold; the refund marking runs in the refund
sweep.

### Rooms

**V67. Someone removed from a room could come back in for a few minutes. Medium.**
A LiveKit token stays valid for 5 minutes. Someone the host removed, someone
who blocked a member, or someone banned mid-room could rejoin the LiveKit room
with the token they still had, and post to everyone, even though the server's
member list no longer had them.
Fix: the server compares each room's LiveKit participants with its member
list every 10 seconds and removes anyone who isn't on it. The app also holds
back messages and game moves from anyone not on the server's list, and drops
them if they still aren't a member after a refresh. Tests:
`someone_not_in_a_room_is_taken_out_of_its_livekit_room` and `someone who is
not on the member list can't post, even with a valid token`.

### Photos and translation

**V68. A small photo could claim to be enormous. Medium.**
A view-once photo is at most 200 KB, but a JPEG's header can say it is 30,000
by 30,000 pixels. Decoding that to scan or show it would need gigabytes and
crash the other phone.
Fix: before anything decodes a photo from the other phone, the app reads the
size from the header and refuses anything over 1,280 pixels a side (Tapri
itself sends at most 1,024). The viewer also decodes at no more than that
width. Tests: `a photo whose header claims a huge size is never decoded or
shown`, and 20,000 random headers in `R4: a JPEG header reader survives random
bytes`.

**V69. A translation could show what the filter had blocked. Low.**
The filter checks messages as they arrive, but a phone number written out in
words in one language can come back as digits in another.
Fix: translations pass through the same filter, and are dropped if they fail.
Test: `a translation that turns into a phone number is not shown`.

**V70. "Watch together" asked you to say yes without saying what to. Low.**
A stranger could propose any YouTube video, and all you saw was that they
wanted to watch something.
Fix: a "See what it is" button looks up the video's title on YouTube (only
when tapped, so nothing goes to YouTube before you choose), and says plainly
when a video is age-restricted or private. Nothing plays until you accept.

### Bugs found while testing

Not security issues, but found by the new tests: three in-chat cards (the game
invite, the watch-together offer and the store's buy buttons) would have
failed to draw, because the app's buttons are full width by default. Fixed
with a compact button style, and widget tests now draw each new screen.

### Checked and found fine

- **Games.** Every move is checked on both phones; hidden information (ships,
  secret words, the drawing word) is committed with a hash and checked when
  revealed; the random seed is mixed from everyone's committed seeds, so the
  host can't pick the dice. Coins are only paid when both phones send the
  same move list and the server's own replay of it ends in a win (10 games
  have a server replay, checked against 224 shared recorded games). Limits
  per day, per pair (both ways), shortest game, fewest moves, and no coins
  between two accounts on one phone.
- **Store.** Parallel buys of one item pay once; you can only wear what you
  own; skin colours from the server are checked before use.
- **Reconnect.** Both people must ask within minutes; both pay or neither;
  refused after a block or a report either way, or for a chat that ended in
  one.
- **Server-only notices.** Photo tickets and tips come from the server as
  packets with no sender, which no phone can fake. A photo the server didn't
  announce is dropped.
- **Verification selfies.** JPEG only, at most 180 KB, encrypted in the
  database, viewed by staff only through the audited admin route, deleted
  the moment a decision is made, and after 7 days if nobody decides.
- **Icebreakers** travel as numbers from the server's list, so they can't
  carry text. **Events** can only be created by admins, are checked to be live
  when someone joins with one, and match only people in the same event.
- **Random packets.** Thousands of random game packets at every one of the 25
  games, and random packets of every new kind at the chat, never crashed or
  changed a result.
- `cargo audit` and `cargo deny`: still clean (the one warning is chrono
  marked unmaintained, which has no fix and no known flaw). `gitleaks`: no
  secrets; the only hits are in Flutter's build cache, which isn't committed.

### Round 4 known risks

- **The losing player can refuse to report a coin game.** Then nobody is paid.
  Coins are small, so this is accepted.
- **Two people can still trade wins** up to the per-pair cap (2 games a day by
  default). V65 means those coins can't become money.
- **The nudity check runs on the phones.** A modified app can skip its own
  check, but the receiving phone checks every photo again and hides it if it
  can't. No model file is bundled yet, so photos can't be sent until one is
  added (see the checklist). Moderators can't see a reported photo, because
  photos are never stored.
- **YouTube's content.** A stranger can still propose an upsetting video. The
  title preview, the accept step and report cover it; Tapri can't force
  YouTube's restricted mode inside the player.
- **Voice filters weren't run on a phone.** The Android code follows the Dart
  version the tests check, but it assumes the audio buffer WebRTC hands it;
  check it on a device before switching the flag on.
- **Two people who blocked each other joining a room at the same moment**
  could both get in; the block check and the join aren't one step. Rare, and
  either can leave or report.
- **A gesture selfie can be faked** by a determined person. It raises the bar;
  it doesn't prove identity.

### Blind spots in round 4

The same as round 3, plus: ML Kit translation, the TFLite scanner, the
YouTube player, the voice filter and LiveKit's server-sent packets all need a
real phone and real services, so they were checked from the code and with
stand-ins only.

Tests after round 4: server 48 unit, 11 API, 5 billing, 6 deploy-file, 18
feature, 8 property and 40 attack tests; app 123 (plus 2 that need a real server and are skipped). All pass.

## What you need to set before launch

1. `APP_ENV=prod` and real values for every `CHANGE_ME` in `deploy/.env`.
2. `TRUST_PROXY=true` only when the server is behind Caddy or another proxy
   that sets `X-Forwarded-For`. Leave it false on a bare server.
3. MSG91 keys and an approved DLT template, with `OTP_PROVIDER=msg91`.
4. Your own LiveKit key and secret (not `devkey`), with `auto_create` left off.
5. In the AdMob console, set the rewarded ad's server-side verification URL to
   `https://your-domain/v1/rewards/admob-ssv`, then set
   `REWARDED_SSV_REQUIRED=true` and `ADMOB_SSV_AD_UNIT` to your rewarded ad
   unit's number.
6. A release `API_URL` that starts with https.
7. Different values for `JWT_SECRET`, `PHONE_PEPPER`, `ADMIN_TOKEN` and
   `LIVEKIT_API_SECRET`.
8. `OTP_GLOBAL_PER_MIN` and `OTP_GLOBAL_PER_DAY` sized to what you're happy to
   spend on texts.
9. A Play Console service account with access to voided purchases, so refunds
   are taken back.
10. Later: Google Play Integrity on sign-in (see B1).
11. `POSTGRES_PASSWORD`, `TAPRI_DOMAIN` and `LIVEKIT_DOMAIN` in `deploy/.env`,
    both domains pointed at the server, and only ports 80, 443, 7881 and
    50000-50100/udp open in the server's firewall.
12. A release signing key in `app/android/key.properties`.
13. The grievance officer's details, and the lawyer's view on whether the IT
    Rules' 180-day record keeping conflicts with deleting the number at once.
14. A nudity-detection model at `app/assets/models/nsfw.tflite` (with a licence
    that allows use in an app), listed under `assets` in `app/pubspec.yaml`.
    Until then the app refuses to send or show view-once photos.
15. Before creator tips are cashed out: a payout provider with KYC, and payout
    code that pays only tips past `hold_until` and not `disputed` (V66).
16. People to review verification selfies in the admin dashboard's
    Verification tab, within a day.
17. Run voice filters on a real phone before turning on `voice_filters`.
