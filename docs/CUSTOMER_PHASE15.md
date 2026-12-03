# Customer App - Phase C15 (Profile, addresses, account)

Migration: koi nahi (maujooda `Customer`, `CustomerProfile`, `CustomerAddress`, `CustomerPushToken`).

## Backend
- `app/customer/views_customer_account.py` (naya), routes `app/urls.py` mein (sab login zaroori, jawab `no-store`):
  - `GET/POST api/customer/profile/` - naam (3+ harf), email (sahi + unique, warna 409 `email_exists`; badli to `email_verified` false),
    `gender` (male/female/other/khali), `date_of_birth` (YYYY-MM-DD, aaj se pehle). Phone badla nahi jata. `Customer`, `User` aur `CustomerProfile` teeno sync.
  - `GET/POST api/customer/addresses/` - list (default pehle) / naya address. Zyada se zyada 10 (409 `too_many`). Pehla address khud default; `is_default` bhejein to purana default hat jata hai.
  - `PUT/POST/DELETE api/customer/addresses/<id>/` - badlo (jo field na bheji, woh purani rehti hai) / hatao. Default hataya to sab se naya baqi address default ban jata hai.
    Doosre customer ka address 404 `address_not_found`.
  - `POST api/customer/addresses/<id>/default/` - default badlo.
  - Default address badalne par `Customer.address` text bhi sync hota hai (web jaisa).
  - `POST api/customer/password/` - `current_password`, `new_password`, `confirm_password?`, `push_token?`. Password policy wohi jo register par.
    **Kamyabi par purane saare token mar jate hain** (token mein password ka hissa hai) - doosre phones 401 par dobara login karte hain. Jawab mein is phone ka naya `token`.
    Doosre phones ke push token bhi hat jate hain. 10 minute mein 5 ghalat koshish ke baad 429 `rate_limited`.
  - `POST api/customer/delete-account/` - `password` + `confirm: true`. Chalta hua order (pending / confirmed / processing / ready / partially_delivered) ho to 409 `active_order`.
    Warna web wala hi `wipe_customer_account` (ab `views_account_deletion.py` mein, web bhi yahi chalata hai): zaati data saaf, login khatam, orders / hisaab record mein.
- Pate ke saath coordinates save nahi hote (model mein nahi, migration nahi chahiye tha). App ka "Meri maujooda location" button purani `api/customer/location/` se profile location set karta hai.
- Tests: `app/tests_customer_account.py`.

## App
- `models/account.dart`, `services/api.dart` (`profile`, `saveProfile`, `addresses`, `saveAddress`, `deleteAddress`, `setDefaultAddress`, `changePassword`, `deleteAccount`).
- `screens/profile_screen.dart` - naam, email, gender, tareekh-e-paidaish.
- `screens/addresses_screen.dart` + `address_form_screen.dart` - add / edit / delete / default, GPS button.
- `screens/change_password_screen.dart` - kamyabi par naya token save: yeh phone login rehta hai.
- `screens/delete_account_screen.dart` - password + tasdeeq + akhri dialog; chalta order ho to server ka paigham.
- Account tab: Profile badlein, Mere pate, Password badlein, Account hatayein. Checkout ke Address qadam par "Naya address add karein / Pate add-badlein"; wapas aane par list taza.
- Profile photo abhi nahi (image_picker package nahi).

## Kaise test karein
1. Server: `python manage.py test app.tests_customer_account -v 2` (aur purane `tests_customer_*`, `tests_account_deletion`).
2. Do phones par login. Phone 1 par Password badlein -> phone 2 par agli request par "dobara login" aaye, phone 1 chalta rahe.
3. Naya address add karein -> Checkout > Address mein foran nazar aaye. Default badlein / hatayein.
4. Order chal raha ho to Account hatayein -> "order abhi chal raha hai". Deliver / cancel ke baad hata sakte hain; phir purane password se login na ho.
