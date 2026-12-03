# Customer App - Release (Phase C17)

## 1. Audit (C17 se pehle ki haalat -> kya kiya)

| Hissa | Mila | Kya kiya |
|---|---|---|
| Ownership | Har data endpoint `profile.customer` se filter karta hai; doosre ka order/address 404 | Test: ghalat token par har non-public endpoint 401; doosre ka order/track/chat/cancel JSON 404 |
| Token | 30 din expiry + password badalne par band (pehle se) | Expired / tampered token ke tests |
| Rate limit | `CUSTOMER_API_RATE_LIMIT` code mein tha magar settings mein set nahi tha (yani **band**) | Settings mein 240 req / 60 sec (login wale par customer ke hisab se, guest par IP ke hisab se; 429 + `Retry-After`). Login par IP hadd 60 / 5 min, register par 20 / ghanta. `.env` se badal sakte hain, 0 = band, tests mein khud band |
| Ghalti par jawab | View mein `Http404` aaye to Django ka HTML 404 page app ko jata tha | Ab har API par JSON: 404 `not_found`, ghair-mutawaqqa galti 500 `server_error` (traceback / detail app ko nahi, sirf server log mein) |
| Response size | gzip pehle se (customer API par) | Badlav nahi |
| Cache / headers | `no-store` + `nosniff` pehle se | Test se pakka kiya |
| Images | Lists mein `thumb_url` (360 px) pehle se | Badlav nahi |
| Logging | Password / token kahin log nahi | Source-scan test (`LoggingTests`) pakka rakhta hai |
| Crash safety (app) | Global handlers + release mein `CrashView` pehle se | Badlav nahi |
| Timeouts (app) | 25 sec + GET par retry pehle se | Badlav nahi |
| Release | Sirf debug-signed APK | **Signed AAB + APK** workflow `build_customer_release.yml` (secrets se) |
| Version | 1.0.0+1 | **1.0.0 (17)**; `check_app.py` pubspec aur `kAppVersion` ka mel jaanchta hai |

**Nahi kiya (jaan-boojh kar):** dark mode (plan mein optional), final naam (aap ne abhi nahi bataya, neeche dekhein), Play Store listing / screenshots (aap ka kaam), N+1 queries ki profiling (is chat mein Django chal nahi sakta tha; server par `silk` / query log se dekhein).

## 2. Final naam

Abhi placeholder **Customer App**. Naam sirf `APP_NAME` se badalta hai: `build_customer_apk.yml` aur `build_customer_release.yml` ke `env:` mein, dono mein ek jaisa (`check_app.py` farq pakad leta hai).

## 3. Release signing (ek dafa ka kaam)

1. Apne computer par keystore banayein (**kabhi repo / zip mein na daalein, safe backup rakhein; kho gayi to Play Store update band**):
   ```
   keytool -genkeypair -v -keystore customer-upload.jks -alias customer -keyalg RSA -keysize 2048 -validity 10000
   ```
2. `base64 -w0 customer-upload.jks` se text banayein.
3. GitHub > Settings > Secrets and variables > Actions mein:
   `CUSTOMER_KEYSTORE_BASE64`, `CUSTOMER_KEYSTORE_PASSWORD`, `CUSTOMER_KEY_ALIAS`, `CUSTOMER_KEY_PASSWORD`, `GOOGLE_SERVICES_JSON_CUSTOMER`.
4. Actions > **Build Customer Release (Play Store AAB)** > Run workflow. Secret kam ho to workflow saaf error se ruk jata hai (debug key se release nahi banti). Artifact: `customer-release` (AAB + APK).

## 4. Version badalna

`pubspec.yaml` ki `version:` aur `lib/utils.dart` ka `kAppVersion` ek saath badlein (Play Store ke liye `+N` har upload par barhta hai).

## 5. Play Store ki list

- Privacy policy URL + account delete link (app mein Account > Account delete maujood hai; Play Console mein web link bhi dein).
- Icon 512x512, feature graphic, screenshots, Data safety form.
