# Random chat app: full plan

Dec 18, 2026 · @Manthan Sharma

## Summary

Build an 18+ stranger text chat app for India on LiveKit, launch on Android first, and earn mainly from a paid tier and coins, with ads for free users.

- **Product:** one tap matches two online strangers for a text chat. Messages pass through and are never saved on our servers.
- **Version 1:** phone OTP sign-up with an 18+ check, match, chat, Skip, report and block, an automatic abuse filter, banner ads, and an admin dashboard with feature flags.
- **Growth:** 24 more features switch on one at a time behind server-side flags, each in the free, paid or coins tier.
- **Stack:** Rust backend (matching, flags, moderation, admin API), self-hosted LiveKit for realtime, since LiveKit Cloud’s per-minute billing would cost more than ads earn, Flutter or React Native for the mobile app.
- **Money:** ads cover free users, but a Plus subscription and coin gifts are expected to earn most of the revenue.
- **Biggest risk:** app store rejection or removal if moderation is weak. Apple’s guideline 1.2 now says random or anonymous chat apps do not belong on the App Store, so the iPhone version needs verified profiles and interest matching.

Open random chat for anyone is the default on Android. A focused version, like language practice, is listed under Decisions, and it is also the safest route onto iPhone.

## Product vision and users

The app gives adults in India a quick, safe way to talk to someone new, with nothing kept once the chat ends.

- **Who it’s for:** Indian adults aged 18 to 30 on Android, mostly in tier 1 and tier 2 cities, who want to chat, practise English, or pass time.
- **Languages:** English, Hindi and Hinglish at launch, then regional languages.
- **The promise:** one tap to a real person, private by design, and a quick exit with Skip or Report.
- **Working name:** to be chosen. A name that suggests talk or practice reads better to app reviewers than one that suggests strangers or hookups.

The app wins on three things: speed to a match, a feeling of safety, and features that make chats better than other stranger apps.

## Version 1 scope

Version 1 is text chat only, with every safety tool the stores ask for and an admin dashboard to run it.

**In version 1**

1. Sign-up with phone OTP, date of birth, an 18+ confirmation, and acceptance of the community rules. Users cannot skip the rules screen.
2. A nickname and avatar, no real names shown.
3. One-tap match with a random online user, then text chat over LiveKit.
4. Skip and Next, with a short cooldown to stop rapid cycling.
5. Report and Block on every chat screen, clearly labelled.
6. An automatic filter for abuse, phone numbers, links and sexual words in English, Hindi and Hinglish.
7. Banner ads on the waiting screen and between chats, never over a live chat.
8. In-app account deletion plus a web page for deletion requests.
9. Published contact details, community rules, terms, a privacy policy, and a named grievance officer.
10. An admin dashboard: feature flags, the report queue, bans, and basic numbers.

**Not in version 1:** photos, voice, video, friends, payments and coins. Each comes later as a flag.

## Features as flags

Every feature after version 1 ships behind a server-side flag, so it can be switched on for a test group, a region, or everyone, and switched off in seconds.

Tiers: **Free** for everyone, **Plus** for the monthly subscription, **Coins** for one-off purchases. Phase is when it ships (see Build roadmap).

| # | Flag | Tier | How it earns | Phase |
| --- | --- | --- | --- | --- |
| 1 | Interest and language matching | Plus | Main reason to subscribe | 2 |
| 2 | Region and age-range filters | Plus | Subscription | 2 |
| 3 | Voice chat, then video chat | Free with a daily limit, unlimited on Plus | Subscription upsell | 4 |
| 4 | Add friend (both agree) | Free | Retention, more ad views | 3 |
| 5 | Group rooms for 5 to 10 people | Free | Ads, retention | 5 |
| 6 | Icebreakers and mini games | Free | Longer chats, more ad views | 3 |
| 7 | Virtual gifts and coins | Coins | Coin sales, top earner | 3 |
| 8 | Live translation | Plus add-on | Add-on fee | 5 |
| 9 | Rewarded ads for extra skips | Free | Highest-paying ad format | 2 |
| 10 | Verified badge (selfie check) | Plus or Coins | Fee, and trust | 3 |
| 11 | View-once photos with nudity scan | Plus, friends only | Subscription | 5 |
| 12 | Karma score | Free | Protects the product | 2 |
| 13 | Voice-only hosted rooms | Free | Ads, gifts to hosts | 5 |
| 14 | Creator rooms with tips | Coins | Share of tips | 6 |
| 15 | Moods before matching | Free | Better matches | 2 |
| 16 | Watch together | Plus | Subscription | 6 |
| 17 | Voice filters | Coins | Filter packs | 4 |
| 18 | Profile themes and chat skins | Coins | Cosmetic sales | 3 |
| 19 | AI chat buddy when nobody is online | Free, labelled as AI | Keeps users from leaving | 2 |
| 20 | Daily streaks and rewards | Free | Retention | 3 |
| 21 | Reconnect with a skipped match (both agree) | Coins | Per use | 4 |
| 22 | Timed theme events | Free | Ad spikes, sponsors | 4 |
| 23 | Boost to be matched first | Coins | Per 30 minutes | 4 |
| 24 | Admin dashboard | Internal | Runs everything | 1 |

Safety rules for flags: voice, video and photos stay off for anyone with a recent report, an unverified account, or a low karma score. The AI buddy is always labelled as AI.

## Tech stack and architecture

A Rust backend handles accounts, matching, flags, reports and billing, while chat messages travel phone to phone through LiveKit and never touch our database.

*Diagram: Chat messages travel through LiveKit and never reach the backend (architecture · app, Rust backend, LiveKit, data stores)*

The backend only hands out room tokens; the messages themselves stay between the two phones and LiveKit.

| Part | Choice | Why |
| --- | --- | --- |
| Mobile app | Flutter (one codebase for Android and iPhone) | LiveKit has a Flutter SDK, and it is quick for one developer. React Native also works. |
| Realtime | Self-hosted LiveKit (open source) on our own servers; LiveKit Cloud only for testing or for voice and video peaks | Text over data packets now; the same room carries voice and video later. |
| Backend API | Rust with Axum and Tokio | Fast, low memory, and matches your other projects. |
| Matching | Rust service with a Redis queue | Pairs waiting users in milliseconds, then creates a two-person room and short-lived tokens. |
| Feature flags | Flags table in Postgres, cached in Redis, sent to the app at start | Turn features on by user, tier, region or percentage, with an instant kill switch. |
| Database | Postgres | Accounts, bans, reports, flags, purchases. No chat text. |
| Moderation | Word and link filter in the app, plus an image scan service for photos later | Blocks abuse before it is sent, without the server reading chats. |
| Admin dashboard | Web app (React or Leptos) on the same Rust API | Flags, report queue, bans, numbers. |
| Ads and payments | AdMob, Google Play Billing, Apple in-app purchase | Store rules require store billing for digital goods. |
| Sign-in | Phone OTP through an Indian SMS provider such as MSG91, or Firebase Auth | Cheap OTPs in India and one account per number. |

**How a match works**

1. The app asks the backend to match, with the user’s flags and filters.
2. The matching service pairs two waiting users and creates a LiveKit room for them.
3. Each phone gets a token valid for that room only, for a few minutes.
4. Messages go phone to LiveKit to phone. When either user skips, the room is closed and nothing is kept.

**Cost note:** LiveKit Cloud’s free Build plan includes 5,000 connection minutes a month, and Ship costs $50 a month for 150,000 minutes, then $0.0005 a minute ([LiveKit pricing](https://livekit.com/pricing)). The page does not say text-only users are billed differently, so each person in a room is assumed to count. At 10,000 daily users chatting 30 minutes a day that is about 9 million minutes a month, roughly $4,000 on the Ship plan, which is more than ads would earn. So text chat should run on a self-hosted LiveKit server, where cost is just the server.

## What is and isn’t stored

Chat text is never saved on our servers, but a few records must be kept so abuse can be acted on and the law can be followed.

| Data | Stored? | Where and for how long |
| --- | --- | --- |
| Chat messages | No | Only on the two phones while the chat is open, deleted when it ends |
| Who matched with whom | Short log only | Room id, both user ids and times, kept 90 days for abuse reports and police requests |
| A reported chat | Yes, only when reported | The reporter’s phone attaches the last 20 messages to the report; kept 90 days, then deleted unless a case is open |
| Phone number and date of birth | Yes | Postgres, encrypted, until the account is deleted |
| Nickname, avatar, interests | Yes | Postgres, until the account is deleted |
| Bans and karma | Yes | Tied to the phone number and device, so banned users can’t sign up again |
| Purchases and coin balance | Yes | Needed for refunds and tax |
| Friend list (later) | Yes, when both agree | List only, never the messages |

The app should say this plainly on the sign-up screen: “Your chats are not saved. If you report someone, the last few messages are sent to our safety team.”

India’s Digital Personal Data Protection Rules, notified on 14 November 2025, phase in over 18 months. They require clear consent notices, erasure after one year of inactivity with 48 hours’ notice, and breach reports, with penalties up to Rs 250 crore ([India Briefing](https://www.india-briefing.com/news/dpdp-rules-2025-india-data-protection-law-compliance-40769.html)). Building to these rules from day one is cheaper than adding them later.

## Safety and compliance

The App Store is the hardest gate: Apple’s guideline 1.2 says apps used for “Chatroulette-style experiences, random or anonymous chat” do not belong on the App Store and may be removed without notice ([Apple](https://developer.apple.com/app-store/review/guidelines/)). Google Play allows user chat apps if they meet its content rules.

**What each gate asks for**

| Gate | What it requires | How the plan meets it |
| --- | --- | --- |
| Apple App Store, guideline 1.2 | A filter for objectionable content, reporting with timely responses, blocking, published contact details; random or anonymous chat not allowed | Launch on Android first. For iPhone, ship a version with verified, persistent profiles and interest or language matching, and book an App Review consultation before submitting |
| Apple, guidelines 4.7.5 and 5.1.1(v) | An age restriction based on verified or declared age; in-app account deletion | 18+ date-of-birth gate, in-app delete |
| Google Play, user-generated content | Terms users must accept before using, in-app report and block for users and content, ongoing moderation ([Google Play](https://support.google.com/googleplay/android-developer/answer/12923286?hl=en)) | Rules screen at sign-up, Report and Block on every chat, report queue in admin |
| Google Play, account deletion | An in-app path and a web link to delete the account and its data ([Google Play](https://support.google.com/googleplay/android-developer/answer/13327111?hl=en)) | Delete in settings plus a web form |
| AdMob | Content next to ads must follow AdMob policies; Google suggests a content policy, filters, reporting and reviewers, and pausing ads on unreviewed content ([AdMob](https://support.google.com/admob/answer/3011913?hl=en)) | Ads only on the waiting and between-chat screens, never inside a chat |
| India IT Rules 2021 | A grievance officer whose contact is published, who acknowledges complaints within 24 hours and resolves them within 15 days; nudity, sexual content and impersonation removed within 24 hours of a complaint ([PIB](https://pib.gov.in/PressReleasePage.aspx?PRID=1700749)) | Named grievance officer, in-app grievance form, 24-hour report review |
| IT Rules 2022 amendment | Requests to remove certain content resolved within 72 hours, and users can appeal to a Grievance Appellate Committee ([SFLC.in](https://sflc.in/information-technology-intermediary-guidelines-and-digital-media-ethics-code-amendment-rules-2022/)) | Report queue sorted by deadline in admin |
| IT Rules record keeping | Keep blocked content and related records for 90 days ([PRS](https://prsindia.org/billtrack/the-information-technology-intermediary-guidelines-and-digital-media-ethics-code-rules-2021)) | 90-day match log and report store |
| If the app grows large | Significant social media intermediaries need a resident chief compliance officer, a 24x7 nodal contact, monthly compliance reports, and first-originator tracing for messaging on court order ([PIB](https://pib.gov.in/PressReleasePage.aspx?PRID=1700749)) | Plan legal help before the user count nears the government’s threshold |

**Safety features in version 1**

- 18+ gate at sign-up, with the phone number tied to one account.
- Report and Block on every chat, with reasons such as nudity, harassment, or “seems under 18”.
- A reported user is paused from matching at once until a moderator reviews.
- Filters for links, phone numbers and abusive words, so chats can’t be moved to other apps quickly.
- No photos, voice or video until the user is verified and has a clean record.
- Rate limits on skips and new accounts per device.
- A safety tips screen and a link to report to Indian cybercrime help.

A lawyer familiar with the IT Rules and the DPDP Act should review the terms, privacy policy and grievance process before launch.

## Money

At 10,000 daily users the app could earn roughly Rs 1.3 lakh a month before costs, and ads would be only about a third of it. Every number here is an estimate to plan with, not a forecast.

**Ad rates in India (Android, per 1,000 views)**

| Format | Rate seen | Source |
| --- | --- | --- |
| Banner | $0.05 to $0.20 | [Business of Apps](https://www.businessofapps.com/guide/mobile-app-advertising-cpm-rates/) (2021 to 2022 data), [Multibagg](https://www.multibagg.ai/market-pulse/articles/cpm-gap-india-global-rates-cmrhgo9uahz46nw0juq794cd0) (developer reports) |
| Interstitial | $0.50 to $0.90 | Same sources |
| Rewarded | about $0.85 to $1 | Multibagg (developer reports) |

These rates are low, which is why ads alone can’t carry the app.

**Example month at 10,000 daily users (about 30,000 monthly users)**

| Stream | Assumption | Rough income per month |
| --- | --- | --- |
| Ads | 6 banners, 1 interstitial and 0.5 rewarded ads per user per day | about Rs 42,000 |
| Plus subscription | Rs 99 a month, 2% of monthly users subscribe | about Rs 50,000 after store fees |
| Coins and gifts | 1% of monthly users spend Rs 150 | about Rs 38,000 after store fees |
| **Total** |  | **about Rs 1.3 lakh** |

Store fees on subscriptions and coins are about 15 to 30 percent (approximate, check current Play and App Store rates). Conversion rates of 1 to 2 percent are common rules of thumb for free apps, not measured figures for this app.

**Main costs at that size (rough)**

- Servers for the Rust backend, Postgres, Redis and self-hosted LiveKit: about Rs 10,000 to 25,000 a month.
- SMS OTPs: a few paise each, rising with sign-ups.
- Moderation: one part-time reviewer at first, more as reports grow.
- Image and nudity scanning, once photos or video launch.

**Pricing ideas:** Plus at Rs 99 a month or Rs 699 a year; coin packs from Rs 29; Boost and Reconnect at 20 to 50 coins.

## Build roadmap

Six phases, each ending in a release you can measure before starting the next.

1. **Phase 1, version 1 (text chat on Android):** sign-up and 18+ gate, matching, text chat, Skip, Report and Block, filters, banner ads, account deletion, admin dashboard with flags and report queue, grievance page. Closed test with 100 to 200 friends, then open testing on Play. Gate: reports reviewed within 24 hours, and no store warnings.
2. **Phase 2, better matches and first money:** interest and language matching, moods, region and age filters, karma score, AI chat buddy, rewarded ads, and the Plus subscription. Gate: people stay for at least 5 minutes a session.
3. **Phase 3, coins and loyalty:** coins, gifts, themes and skins, verified badge, add friend, icebreakers and games, daily streaks. Gate: paying users above 1 percent.
4. **Phase 4, voice:** voice chat (verified users only), voice filters, Reconnect, Boost, timed events. Gate: voice reports stay under control.
5. **Phase 5, rooms and photos:** group rooms, voice-only hosted rooms, view-once photos with nudity scan, live translation, then video for verified users.
6. **Phase 6, creators and iPhone:** creator rooms with tips, watch together, and the iPhone app in its verified, interest-based form after an App Review consultation.

Phases 1 and 2 are the minimum to learn whether people come back and pay.

## Main risks

| Risk | What it would do | How to reduce it |
| --- | --- | --- |
| Apple rejects or removes the app | No iPhone users | Android first; iPhone only as a verified, interest-based app |
| Play suspends the app over weak moderation | The app disappears overnight | Report queue reviewed daily, filters, quick bans, clear rules screen |
| Minors sign up despite the 18+ gate | Legal and safety harm, the reason Omegle shut down in 2023 ([NPR](https://www.npr.org/2023/11/09/1211807851/omegle-shut-down-leif-k-brooks)) | “Seems under 18” report reason, instant pause, verified badge for voice and video |
| Too few people online | Long waits, users leave | Launch with events at set hours, AI buddy, invite-only start in one city or college group |
| AdMob limits ads | Ad income drops | Ads off chat screens; rely on Plus and coins |
| Realtime costs grow faster than income | Losses | Self-hosted LiveKit, voice and video only for paying or verified users |
| Legal duties as the app grows | Fines or blocking in India | Grievance officer from day one, a lawyer’s review, DPDP-ready consent and deletion |

## Decisions for Manthan

- **Open or focused:** open random chat for any adult (this plan’s default on Android), or a focused app such as English or language practice partners. The focused version is easier to market, safer, and the likely route onto iPhone.
- **App name:** a name that suggests talking or practice, not strangers.
- **Mobile framework:** Flutter (suggested) or React Native.
- **Grievance officer:** who it will be, with a published email and phone.
- **Plus price:** Rs 99 a month is the starting suggestion.

## Sources

Pages read on 18 December 2026.

- [Apple App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/)
- [Google Play user-generated content policy](https://support.google.com/googleplay/android-developer/answer/12923286?hl=en)
- [Google Play account deletion requirements](https://support.google.com/googleplay/android-developer/answer/13327111?hl=en)
- [AdMob guidance on user-generated content](https://support.google.com/admob/answer/3011913?hl=en)
- [PIB press release on the IT Rules 2021](https://pib.gov.in/PressReleasePage.aspx?PRID=1700749)
- [PRS summary of the IT Rules 2021](https://prsindia.org/billtrack/the-information-technology-intermediary-guidelines-and-digital-media-ethics-code-rules-2021)
- [SFLC.in on the IT Rules 2022 amendment](https://sflc.in/information-technology-intermediary-guidelines-and-digital-media-ethics-code-amendment-rules-2022/)
- [India Briefing on the DPDP Rules 2025](https://www.india-briefing.com/news/dpdp-rules-2025-india-data-protection-law-compliance-40769.html)
- [LiveKit Cloud pricing](https://livekit.com/pricing)
- [Business of Apps ad rates](https://www.businessofapps.com/guide/mobile-app-advertising-cpm-rates/)
- [Multibagg on India ad rates](https://www.multibagg.ai/market-pulse/articles/cpm-gap-india-global-rates-cmrhgo9uahz46nw0juq794cd0)
- [NPR on Omegle’s shutdown](https://www.npr.org/2023/11/09/1211807851/omegle-shut-down-leif-k-brooks)
