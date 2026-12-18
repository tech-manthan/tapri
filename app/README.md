# Tapri app (Flutter, Android first)

Random one-to-one text chat. Messages go phone to phone over LiveKit data
channels and are never stored on the server. A report sends the last 20
messages to moderators, and that is the only time a chat leaves the phone.

## Run it

1. Start the server and LiveKit: `cd ../deploy && docker compose up` (see the
   root README). With `OTP_PROVIDER=dev` every code is `123456`.
2. Run the app on an Android emulator:

   ```
   flutter run --dart-define=API_URL=http://10.0.2.2:8080
   ```

   On a real phone use your computer's LAN address, or an HTTPS URL. Release
   builds only allow HTTPS (`android/app/src/main/res/xml/network_security_config.xml`).

Other build settings (`--dart-define`):

| Name | Default | What |
|---|---|---|
| `API_URL` | `http://10.0.2.2:8080` | Tapri server |
| `ADMOB_BANNER` | Google test id | Banner ad unit |
| `ADMOB_REWARDED` | Google test id | Rewarded ad unit |
| `ADS` | `true` | `false` builds with no ads SDK calls |

## Release signing and AdMob

Create `android/key.properties` (never committed):

```
storeFile=/path/to/upload-keystore.jks
storePassword=...
keyAlias=upload
keyPassword=...
admobAppId=ca-app-pub-XXXXXXXX~YYYYYYYY
```

## Layout

- `lib/core`: API client, session store, chat filter, flags, models
- `lib/services`: phone sign-in (behind `PhoneAuthService`), LiveKit chat
  transport (behind `ChatTransport`), ads (behind `AdsService`), typed API
- `lib/state`: `AppState` (who is signed in, flags, limits) and
  `ChatController` (one chat, in memory only)
- `lib/screens`: welcome, sign-up and 18+ gate, profile, home, matching,
  chat, report, filters, Tapri Buddy, friends, rooms, Plus, me

Features are switched on from the admin dashboard through feature flags; the
app hides anything the server doesn't list as on.

## Tests

```
flutter analyze
flutter test
```

`test/app_flow_test.dart` runs the whole flow (sign up, 18+ gate, profile,
match, chat, phone-number filter, report with the last messages, skip) against
an in-memory fake server and a loopback chat line.
