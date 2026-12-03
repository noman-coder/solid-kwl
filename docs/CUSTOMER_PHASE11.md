# Customer App - Phase C11 (Push notifications, app side)

Backend: koi tabdeeli nahi (C2: `app/customer_push.py`, `CustomerPushToken`, `api/customer/push-token/`).

## App mein kya aaya
- `services/push.dart`: Firebase + 2 channel (`order_updates` high, `offers`), token register / refresh, tap sunna, `Push.stop()` logout par.
- `widgets/in_app_banner.dart`: app khuli ho to upar banner (offers channel band ho to offers ka banner nahi).
- `screens/notification_permission.dart`: login ke baad ek dafa ijazat ka screen (Android 13+).
- `screens/permissions_help.dart`: Account > Notification madad (ijazat, battery, push status, offers, Xiaomi/Oppo/Vivo steps).
- `app_state.dart`: login / refresh par push sync, logout par server se token hatana + `Push.stop()`, `ordersVersion`.
- `shell.dart`: banner, tap -> Order Detail, app wapas khulne par refresh. `orders_tab.dart` / `order_detail.dart`: push par chupke se taza.
- `tool/patch_manifest.py`: battery permission. `tool/check_app.py`: naye files ki jaanch + map tile URL ki ijazat (C10 ki line pehle jaanch fail karti thi).

## Kaise test karein (APK)
1. GitHub secret `GOOGLE_SERVICES_JSON_CUSTOMER` maujood ho, **Build Customer APK** chalayein, APK install karein, login karein; ijazat dein.
2. Server par: `python manage.py test_customer_push <phone>` (offers ke liye `--channel offers`) - app band + screen lock par alert aaye, tap par app khule.
3. Vendor se order accept karwayein - alert aaye; tap par wohi Order Detail khule (app band, background, khuli teeno mein).
4. Account > Logout, phir vendor se status badlwayein - is phone par alert na aaye.
5. Phone settings mein Offers channel band karein - offer alert na aaye; order alert phir bhi aaye.
