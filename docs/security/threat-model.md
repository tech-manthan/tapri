# Tapri threat model

Written for round 3 of the security review (docs/security/report.md). It says
what we protect, from whom, and where each protection lives, then maps the
code to the OWASP checklists for servers (ASVS 4.0, level 2) and mobile apps
(MASVS 2).

## What we protect

| Asset | Where it lives | Why it matters |
|---|---|---|
| Chat messages | Phone to phone over LiveKit data packets; never on our servers | The product promise. A leak would end trust. |
| Report transcripts (last 20 messages) | `reports.messages`, until handled or 30 days | The only stored chat text. |
| Phone numbers | Encrypted (`phone_enc`) plus a keyed hash (`phone_hash`) | Personal data; enables harassment and SIM attacks. |
| Date of birth | Encrypted (`dob_enc`) plus birth year | Age gate; personal data. |
| Who met whom | `match_log`, 90 days | Social graph; lawful requests. |
| Sessions | JWT on the phone, revocable by `token_version` | Account takeover. |
| Money: Plus, coins | `users`, `purchases`, `coin_ledger` | Fraud and refund abuse. |
| Daily limits (skips, ads, voice minutes) | `daily_usage`, `match_log` | The free tier's limits are what sell Plus. |
| Moderation state (pauses, bans) | `users.status`, `bans` | Safety of everyone else. |
| Coin game results | Moves held in server memory until checked, then dropped; `game_rewards` 90 days | Coins are paid from them (round 4). |
| Creator earnings and tips | `users.creator_earnings`, `tips` (held 120 days) | Meant to become money one day: the target of coin farming and refund fraud (V65, V66). |
| Verification selfies | `verification_requests.photo`, encrypted, deleted on decision or after 7 days | A face, tied to an account. |
| View-once photos | Phone to phone only; `photo_log` keeps who sent one to whom, 30 days | Unwanted or abusive images; device crashes (V68). |
| Room membership | Server memory while open; `room_members` 90 days | Who was in which room, for reports. |
| Server secrets | `deploy/.env` | Unlock everything above. |
| Availability | The one server, Postgres, LiveKit | A random-chat app with nobody online is dead. |

## Who attacks, and how

| Attacker | Can do | Main threats | Where it's stopped |
|---|---|---|---|
| Anonymous person on the internet | Call any public endpoint, open many connections, rotate addresses | Code guessing, text bombing, scans of exposed services, floods | Per-number, per-address (/64) and server-wide limits (V2-V5, V38, V40); only Caddy and LiveKit media exposed (V50-V53); header deadlines (V54) |
| Signed-in user with a modified app | Send any request or packet, lie about everything the app reports | Skip and ad limits, coin races, fake reports, fake goodbyes, filter bypass | Server decides from its own data or LiveKit's (V8, V29-V31); atomic updates (V10, V11, V61); signed ad callbacks (V9, V42); receive-side filter (V24) |
| Malicious matched stranger | Talk, send packets, report, block, return with new accounts | Harassment, contact sharing, grudge reports, stalking, recording | Filters both ways, device-wide blocks (V34), reporter standing (V33), deletion doesn't reset (V32), no screenshots (V49) |
| Account farmer | Many numbers and phones | Fresh skips, report weight, coin farming | 3 accounts per phone (V39), same-phone reporters count once (V33), gifts carry no value out |
| Coin farmer turning free coins into money | Many accounts, scripted games, refunds | Win trading, tipping farmed or refunded coins to their own creator account | Server replays coin games and caps them per day and per pair (round 4); only bought coins can be tipped (V65); tips held 120 days and marked on refund (V66) |
| Removed or blocked room member | A LiveKit token valid for 5 more minutes | Coming back into a room to harass | Server removes non-members from LiveKit every 10 seconds; phones ignore non-members (V67) |
| Insider moderator | Holds the admin token | Reading transcripts, unfair bans, flag changes | Every admin action logged with address (V64); transcripts cleared on resolve and after 30 days (V57). One shared token remains (C1). |
| Network attacker | Watch or change traffic | Steal sessions and codes | HTTPS only through Caddy, HSTS, release builds refuse http (V26, V53); system CAs only on Android; no pinning (A3) |
| Compromised dependency | Code that runs inside the server or app | Data theft | `cargo audit`, `cargo deny` (sources and licences), locked builds; small dependency set. Not fully preventable (C3). |
| Lost or stolen phone | The app's storage | Session reuse | App-private storage, no backups, sign out everywhere (A4) |

## Trust boundaries

1. Phone to Caddy: the internet. Everything the app sends is untrusted.
2. Caddy to the server: internal Docker network; Caddy writes the only
   X-Forwarded-For value the server trusts.
3. Server to Postgres and LiveKit's API: internal network, credentials from
   `.env`.
4. Phone to phone (LiveKit data): untrusted in both directions; each phone
   checks what it receives.
5. Google (Play, AdMob) to the server: trusted only with Google's signature,
   and only for our own ad unit and package.

## OWASP ASVS 4.0, level 2 (server)

| Chapter | Status | Notes |
|---|---|---|
| V1 Architecture | Met | This document; boundaries above; secrets only in `.env`. |
| V2 Authentication | Partly | OTP only: 6 digits, 5 min, 3 tries, per-number, per-address and server-wide limits. No second factor and no device check (Play Integrity is B1). |
| V3 Sessions | Met | HS256 JWT with a 24+ character secret, 30-day expiry, revocation by `token_version`, sign out everywhere. |
| V4 Access control | Met | Every route checks the signed-in user; reports, gifts, friends and leave check the user is part of the chat; admin needs the token, locked out after 10 wrong tries. |
| V5 Validation and encoding | Met | Typed JSON bodies, length limits, NUL refused, bound SQL values only, HTML escaped on every page. Fuzzed in round 3. |
| V6 Cryptography | Met | AES-256-GCM with random nonces, HMAC-SHA256 with a pepper, CSPRNG codes and ids, constant-time token checks. Key rotation isn't built (C2). |
| V7 Errors and logging | Partly | Safe error replies, database errors log no values, LiveKit logs only warnings, logs rotate. No central log store or alerting. |
| V8 Data protection | Partly | Minimal data, encryption at rest for number and birth date, retention jobs, `no-store` caching. Backups of Postgres aren't set up or encrypted yet. |
| V9 Communications | Met in the deploy files | Caddy HTTPS with HSTS; internal traffic stays on the Docker network. Depends on you deploying with them. |
| V10 Malicious code | Partly | Dependency audit and source checks; nothing signs or verifies the built image. |
| V11 Business logic | Met | The bulk of rounds 1-3: limits, races, refunds, rewards, moderation. |
| V12 Files and resources | Not applicable | No uploads. |
| V13 API | Met | JSON only, body limit 256 KB (1 MB at Caddy), CORS needs no cookies, timeouts. |
| V14 Configuration | Met | Prod refuses to start with placeholders, shared secrets, dev SMS, sample LiveKit key; non-root read-only container; pinned lockfile. Image tags aren't pinned (A10). |

## OWASP MASVS 2 (Android app)

| Group | Status | Notes |
|---|---|---|
| STORAGE | Partly | Session in app-private storage, backups off. Not in the Android keystore (A4). |
| CRYPTO | Met | The app does no crypto of its own; TLS by the system. |
| AUTH | Met | Server-side sessions; the app holds only a token. |
| NETWORK | Partly | HTTPS only in release, system CAs only, cleartext off. No certificate pinning (A3). |
| PLATFORM | Met, not run on a phone | Only the launcher screen exported, no deep links, no WebView of ours, no clipboard use, screenshots blocked. The merged manifest from plugins wasn't checked (no APK build here). |
| CODE | Met | Dependencies current; release builds refuse the debug key; minify on. |
| RESILIENCE | Not met, by choice | No root, tamper or emulator detection. The server never trusts the app, so this would only slow attackers. |
| PRIVACY | Partly | Privacy page now matches what's kept. Non-personalised ads only. Needs the lawyer review. |

## What the checklists leave over

- **C1.** One shared admin token. The audit log shows what was done and from
  where, not by whom. Separate moderator accounts are the next step once more
  than one person moderates.
- **C2.** No key rotation for `DATA_KEY_HEX` or `PHONE_PEPPER`. Changing either
  today would lock out every existing account.
- **C3.** A malicious update of a dependency would run with the server's
  access. The lockfile pins versions; review updates before taking them.
