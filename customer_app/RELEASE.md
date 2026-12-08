# Customer App - Release (Phase C17)

## 1. Audit (state before C17 -> what was done)

| Area | Found | Done |
|---|---|---|
| Ownership | Every data endpoint filters by `profile.customer`; another user's order/address is 404 | Test: every non-public endpoint returns 401 with a bad token; another's order/track/chat/cancel is JSON 404 |
| Token | 30-day expiry + revoked on password change (already) | Tests for expired / tampered tokens |
| Rate limit | `CUSTOMER_API_RATE_LIMIT` was in the code but not set in settings (so **off**) | Set to 240 req / 60 sec (per customer when logged in, per IP for guests; 429 + `Retry-After`). IP limit on login 60 / 5 min, on register 20 / hour. Change via `.env`, 0 = off, off automatically in tests |
| Error responses | An `Http404` in a view sent Django's HTML 404 page to the app | Now JSON on every API: 404 `not_found`, unexpected error 500 `server_error` (no traceback / detail to the app, only in the server log) |
| Response size | gzip already (on customer API) | No change |
| Cache / headers | `no-store` + `nosniff` already | Confirmed by test |
| Images | `thumb_url` (360 px) already in lists | No change |
| Logging | No password / token logged anywhere | Source-scan test (`LoggingTests`) keeps it so |
| Crash safety (app) | Global handlers + `CrashView` in release already | No change |
| Timeouts (app) | 25 sec + retry on GET already | No change |
| Release | Debug-signed APK only | **Signed AAB + APK** workflow `build_customer_release.yml` (from secrets) |
| Version | 1.0.0+1 | **1.0.0 (17)**; `check_app.py` checks that pubspec and `kAppVersion` match |

**Not done (on purpose):** dark mode (optional in the plan), final name (not given yet, see below), Play Store listing / screenshots (your task), profiling of N+1 queries (Django could not run in that chat; check on the server with `silk` / query log).

## 2. Final name

The placeholder is **Customer App**. The name changes only via `APP_NAME`: in `env:` of both `build_customer_apk.yml` and `build_customer_release.yml`, the same in both (`check_app.py` catches a mismatch).

## 3. Release signing (one-time task)

1. Create a keystore on your computer (**never put it in the repo / zip, keep a safe backup; if lost, Play Store updates stop**):
   ```
   keytool -genkeypair -v -keystore customer-upload.jks -alias customer -keyalg RSA -keysize 2048 -validity 10000
   ```
2. Turn it into text with `base64 -w0 customer-upload.jks`.
3. In GitHub > Settings > Secrets and variables > Actions add:
   `CUSTOMER_KEYSTORE_BASE64`, `CUSTOMER_KEYSTORE_PASSWORD`, `CUSTOMER_KEY_ALIAS`, `CUSTOMER_KEY_PASSWORD`, `GOOGLE_SERVICES_JSON_CUSTOMER`.
4. Actions > **Build Customer Release (Play Store AAB)** > Run workflow. If a secret is missing the workflow stops with a clear error (no release is built with the debug key). Artifact: `customer-release` (AAB + APK).

## 4. Changing the version

Change `version:` in `pubspec.yaml` and `kAppVersion` in `lib/utils.dart` together (for the Play Store, `+N` goes up on every upload).

## 5. Play Store checklist

- Privacy policy URL + account deletion link (the app has account deletion under Account; give a web link in Play Console too).
- 512x512 icon, feature graphic, screenshots, Data safety form.
