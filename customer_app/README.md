# Customer App (Khanewal Connect - Android)

Grahak (customer) ke liye app. Vendor app (`vendor_app/`) aur rider app ke dhanche par; backend JSON API `api/customer/...`
(`app/customer/views_customer_api.py`). Phase wise ban rahi hai (plan: `docs/Customer_App_Master_Plan.pdf`).

**Abhi: Phase C16 (Notification inbox, support, settings)** - Har tab ke app bar mein bell (nayi ki ginti ka badge) -> Notifications inbox
(har push ki history, tap par order / offers khulta hai, "sab parhi hui"). Settings mein Order updates / Offers ke alert on-off (Order updates band ho to push
nahi jati magar inbox mein entry rehti hai), Madad mein WhatsApp / call / email aur FAQ (guest bhi; Order Detail se us order ka WhatsApp message).
Migration **0069** (2 nayi tables). Backend: `app/customer/views_customer_notifications.py` - `docs/CUSTOMER_PHASE16.md`.

**C15 (Profile, addresses, account)** - Profile badlein (naam, email, gender, dob), Mere pate (add / edit / delete / default, checkout mein foran nazar),
Password badlein (doosre phones logout, yeh phone login) aur Account hatayein (web jaisa; chalte order par mana). Koi migration nahi. Backend:
`app/customer/views_customer_account.py` - `docs/CUSTOMER_PHASE15.md`.

**C14 (Reviews + ratings)** - delivered order par store aur rider ko sitare + tags + comment (ek dafa), apni rating aur vendor ka jawab dobara dekhna,
aur Store page se "Sab reviews dekhein" (average, bars, reviews). Koi migration nahi (maujooda OrderReview). Backend: `app/customer/views_customer_reviews.py` -
`docs/CUSTOMER_PHASE14.md`.

**C13 (Coupons + offers)** - Account > Mere coupons (Available / Used / Expired tab, shartein, expiry, code copy) aur Account > Offers
(chal rahe offers, store wise filter, "X% off" badge, countdown). Checkout par "Mere coupons dekhein" se coupon seedha chuno - har coupon par bataya jata hai
ke is cart par lagta hai ya nahi (aur wajah). Home ke coupons / offers par "Sab dekhein". Koi migration nahi (maujooda Coupon / ProductOffer).
Backend: `app/customer/views_customer_coupons.py` - `docs/CUSTOMER_PHASE13.md`.

**C12 (Wishlist + favorite stores)** - Har product aur store par dil: pasandida mein daalo / nikalo (foran badalta hai, "Wapas" undo, guest ko login
ka prompt). Account > Pasandida (Products / Stores tab, seedha cart mein dalna, khatam stock / band store ka badge) aur Home par "Pasandida stores" ki patti.
Web ke wishlist / favorite stores se sync (wahi tables, migration nahi). Backend: `app/customer/views_customer_favorites.py` - `docs/CUSTOMER_PHASE12.md`.

**C11 (Push notifications, app side)** - Order ka status badalte hi (qubool, tayyar, rider mil gaya, raste mein, deliver, cancel)
phone par alert aata hai, app band ya screen lock ho tab bhi; tap par seedha wohi Order Detail khulti hai (app band / background / khuli, teeno
haalat). Do channel: **Order updates** (high) aur **Offers** (alag, phone ki settings se band ho sakta hai). Login par token server ko, refresh par
dobara, logout / session khatam par hat jata hai. App khuli ho to upar in-app banner aur Orders / Order Detail chupke se taza. Android 13+ ke liye
ijazat ka saaf screen (login ke baad ek dafa) aur Account > Notification madad (battery help, status, offers). Naya backend kaam nahi (C2 ka server hissa).
Files: `lib/services/push.dart`, `lib/widgets/in_app_banner.dart`, `lib/screens/notification_permission.dart`, `lib/screens/permissions_help.dart`.
Pehle: C7 (Cart) - Product / store / search ke "+" ab asli cart mein dalte hain. Cart tab: item card (qty stepper, swipe se
hatao + "Wapas"), subtotal, delivery fee, minimum order warning, free-delivery bar (jahan web deta hai), "qeemat badal gayi" aur "stock
khatam / store band" alert, tab par badge. Guest ka cart phone mein rehta hai aur login par server cart mein jud jata hai. Ek waqt mein
ek store. "Checkout karein" abhi C8 ka intezar karta hai.
Backend: `app/customer/views_customer_cart.py` (+ nayi table `CustomerCart`, migration 0066) - `docs/CUSTOMER_PHASE7.md`.
Pehle: C3 (Flutter foundation + APK build) - `docs/CUSTOMER_PHASE3.md`; C4 (Area + Home) - `docs/CUSTOMER_PHASE4.md`;
C5 (Stores) - `docs/CUSTOMER_PHASE5.md`; C6 (Products: search, detail) - `docs/CUSTOMER_PHASE6.md`.

- App ka naam (placeholder): **Customer App** - `.github/workflows/build_customer_apk.yml` ke `env: APP_NAME` se.
- Package: `com.khanewal.customer.app` (`env: APP_ID`). Server: `env: API_BASE` (app mein kahin dikhta nahi).
- Build: GitHub > Actions > **Build Customer APK** > artifact `customer-apk`. Push ke liye secret `GOOGLE_SERVICES_JSON_CUSTOMER`.
- Static jaanch: `python3 tool/check_app.py`.
