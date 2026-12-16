# customer_web — Flutter WEB version of the customer app

Separate from `customer_app/` (the Android APK). Nothing in `customer_app/` or the Django server code is changed by this folder.

Differences from the APK build:
- No push notifications (push.dart is a no-op stub; firebase_messaging / flutter_local_notifications / permission_handler removed)
- No DNS-fallback tunnel (net_fix.dart removed; it needs dart:io)
- Same UI, same API (https://khanewalconnect.store), same database

Deploy: GitHub Actions > "Deploy Customer Web (Firebase Hosting)" (.github/workflows/deploy_customer_web.yml).
Needed once: GitHub secret `FIREBASE_SERVICE_ACCOUNT` (JSON) and repo variable/secret `FIREBASE_PROJECT_ID`.

IMPORTANT (server): the browser blocks cross-origin API calls unless the Django server allows the web domain.
See SERVER_CORS.md. Without it the web app loads but every API call fails.

Local build:  flutter create --platforms web . && flutter build web --release --dart-define=API_BASE=https://khanewalconnect.store
Keep lib/ in sync with customer_app/lib when the UI changes (only services/push.dart, screens/permissions_help.dart,
screens/notification_permission.dart and main.dart differ).
