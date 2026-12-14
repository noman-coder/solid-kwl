# Customer app - "New version available" window + notification

## What the customer sees
* App opens (or comes back to the foreground): the app asks the server for the newest version.
  If a newer build exists -> window "New version available" with **Update now** (opens Google Play) and **Later**
  ("Later" hides that version for 12 hours). Builds below `min_code` cannot close the window (forced update).
* **Check for update** button: Settings and About & Developer. It always answers (window / "You're up to date" / no internet).
* Notification: every phone joins the Firebase topic `app_updates`; one message reaches all customers.

## Every time you release a new Customer app version
1. Build the AAB (pubspec `version: 1.0.6+23` -> build number 23 must be higher than the last upload; keep
   `kAppVersion` in `customer_app/lib/utils.dart` the same, `tool/check_app.py` checks this).
2. Upload to Play Console and wait until it is LIVE.
3. On the server (after deploy):
       python manage.py set_customer_app_version 23 1.0.6
   optional:  --min 21  (forces builds below 21)   --message "What is new"   --store-url https://...
   (or edit Admin -> System Settings, keys `customer_app_*`).
   `set_customer_app_version --clear` switches the window off.
4. Firebase console -> Engage -> Messaging -> New campaign -> Firebase Notification messages:
   Title "New update available", text "Update now for the latest features and fixes.",
   Target: Topic -> `app_updates`; Additional options -> Custom data: key `type`, value `app_update`; Publish.

## Test before a real release
`python manage.py set_customer_app_version 999 9.9.9`, open the app -> the window appears.
Then `python manage.py set_customer_app_version --clear`.

## Files
* App:    customer_app/lib/services/update_checker.dart (window + checks), push.dart (topic), shell.dart (hooks),
          settings_screen.dart / about_screen.dart (button), api.dart (`/api/customer/app-version/`).
* Server: app/customer/views_customer_appupdate.py, app/management/commands/set_customer_app_version.py,
          route in app/urls.py, tests in app/tests_customer_app_update.py (no migration: uses SystemSetting).
