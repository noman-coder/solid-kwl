# Customer App (Khanewal Connect - Android)

The app for customers. Built on the same structure as the Vendor app (`vendor_app/`) and the rider app; backend JSON API `api/customer/...`
(`app/customer/views_customer_api.py`). Built phase by phase (plan: `docs/Customer_App_Master_Plan.pdf`).

**Now: Phase C16 (Notification inbox, support, settings)** - A bell in every tab's app bar (badge with the unread count) -> Notifications inbox
(history of every push, tapping opens the order / offers, "mark all read"). Settings has on/off for Order updates / Offers alerts (with Order updates off no push
is sent, but the inbox entry stays). Help has WhatsApp / call / email and an FAQ (guests too; from Order Detail, a WhatsApp message about that order).
Migration **0069** (2 new tables). Backend: `app/customer/views_customer_notifications.py` - `docs/CUSTOMER_PHASE16.md`.

**C15 (Profile, addresses, account)** - Edit profile (name, email, gender, dob), My addresses (add / edit / delete / default, shown in checkout at once),
Change password (other phones are logged out, this one stays) and Delete account (like the web; refused while an order is active). No migration. Backend:
`app/customer/views_customer_account.py` - `docs/CUSTOMER_PHASE15.md`.

**C14 (Reviews + ratings)** - On a delivered order: stars + tags + comment for the store and rider (once), view your rating and the vendor's reply again,
and "See all reviews" on the Store page (average, bars, reviews). No migration (existing OrderReview). Backend: `app/customer/views_customer_reviews.py` -
`docs/CUSTOMER_PHASE14.md`.

**C13 (Coupons + offers)** - Account > My coupons (Available / Used / Expired tabs, terms, expiry, copy code) and Account > Offers
(running offers, filter by store, "X% off" badge, countdown). At checkout, pick a coupon directly from your coupons - each one says
whether it applies to this cart (and why not). "See all" on Home coupons / offers. No migration (existing Coupon / ProductOffer).
Backend: `app/customer/views_customer_coupons.py` - `docs/CUSTOMER_PHASE13.md`.

**C12 (Wishlist + favorite stores)** - A heart on every product and store: add to / remove from favorites (changes at once, "Undo", guests are asked
to log in). Account > Favorites (Products / Stores tabs, add straight to cart, out of stock / closed store badge) and a favorite stores strip on Home.
Synced with the web wishlist / favorite stores (same tables, no migration). Backend: `app/customer/views_customer_favorites.py` - `docs/CUSTOMER_PHASE12.md`.

**C11 (Push notifications, app side)** - When an order status changes (accepted, ready, rider assigned, on the way, delivered, cancelled)
the phone gets an alert, even with the app closed or the screen locked; tapping opens that Order Detail (app closed, in background or open).
Two channels: **Order updates** (high) and **Offers** (separate, can be turned off in phone settings). The token is sent to the server on login, again on
refresh, and removed on logout / session end. With the app open there is an in-app banner and Orders / Order Detail refresh quietly. For Android 13+ there is
a clear permission screen (once after login) and a notification help screen in Account (battery help, status, offers). No new backend work (server part from C2).
Files: `lib/services/push.dart`, `lib/widgets/in_app_banner.dart`, `lib/screens/notification_permission.dart`, `lib/screens/permissions_help.dart`.

Earlier: C7 (Cart) - the "+" on product / store / search adds to the real cart. Cart tab: item card (quantity stepper, swipe to
remove + "Undo"), subtotal, delivery fee, minimum order warning, free-delivery bar (where the web offers it), "price changed" and "out of
stock / store closed" alerts, badge on the tab. A guest's cart stays on the phone and merges into the server cart on login. One store
at a time. "Checkout" was still waiting for C8 at that phase.
Backend: `app/customer/views_customer_cart.py` (+ new table `CustomerCart`, migration 0066) - `docs/CUSTOMER_PHASE7.md`.
Earlier: C3 (Flutter foundation + APK build) - `docs/CUSTOMER_PHASE3.md`; C4 (Area + Home) - `docs/CUSTOMER_PHASE4.md`;
C5 (Stores) - `docs/CUSTOMER_PHASE5.md`; C6 (Products: search, detail) - `docs/CUSTOMER_PHASE6.md`.

- App name (placeholder): **Customer App** - from `env: APP_NAME` in `.github/workflows/build_customer_apk.yml`.
- Package: `com.khanewal.customer.app` (`env: APP_ID`). Server: `env: API_BASE` (not shown anywhere in the app).
- Build: GitHub > Actions > **Build Customer APK** > artifact `customer-apk`. Push needs the secret `GOOGLE_SERVICES_JSON_CUSTOMER`.
- Static check: `python3 tool/check_app.py`.
