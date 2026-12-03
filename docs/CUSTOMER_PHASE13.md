# Customer App - Phase C13 (Coupons + offers)

Migration: koi nahi (maujooda `Coupon` / `CouponRedemption` 0056 aur `ProductOffer` 0064).

## Backend
- `app/customer/views_customer_coupons.py` (naya), routes `app/urls.py` mein (sirf naye `api/customer/...`):
  - `GET api/customer/coupons/?tab=available|used|expired&page=&for_cart=1` - **login zaroori** (guest ko 401 `code=auth`).
    - `available`: abhi chalne wale coupons (`coupons.available_for_customer`): label, shartein (min order, max discount, pehle order, kitni dafa, store), expiry.
      `for_cart=1` par har coupon par `usable` / `reason` / `saving` (`coupons.evaluate` se - checkout wale hi qaide, is liye picker aur checkout ka natija kabhi alag nahi);
      lagne wale + zyada bachat pehle. Cart khali ho to `cart_empty=true`, `usable=null`.
    - `used`: sirf is customer ke istemal kiye coupons (order no, kab, kitni bachat). Cancelled order ka coupon wapis mil jata hai: `cancelled=true` + note.
    - `expired`: pichhle 60 din mein khatam hue ya poore istemal ho chuke coupons (`reason`: expired / used_up) - sirf dikhane ke liye.
    - `counts` hamesha teeno tab ke (tab ke label ke liye). Page 20.
  - `GET api/customer/offers/?store=&area=&page=` - guest bhi. `offers.live_offers_qs` ke chal rahe offers: us area ke approved stores ke, active + approved products.
    Har product par `offer_percent`, qeemat (offer overlay: do discount jama nahi, bara wala), `offer_ends_at` aur `ends_in_seconds` (server ke hisab se).
    `stores` = filter chips (store, offers ki tadaad); khula stock pehle, phir bara offer, phir jo jaldi khatam ho. Page 24.
- Vendor coupon sirf approved store ka dikhta hai. Doosre customer ka `used` record kabhi nahi. Koi naya business logic nahi, sab reuse.
- Tests: `app/tests_customer_coupons.py`.

## App
- `models/coupons.dart`, `services/api.dart` (`Api.coupons`, `Api.offers`), `utils.dart` (`timeLeftText`).
- `widgets/coupon_tile.dart`: coupon card (label, shartein, code dabao = copy, expiry; 24 ghante se kam par laal), blocked coupon par wajah.
- `screens/coupons_screen.dart` (Account > Mere coupons, Home > "Aap ke liye coupons" > Sab dekhein): Available / Used / Expired tab (tadaad ke sath),
  pull-to-refresh, skeleton, error + retry, khali halat, agla page. Used par dabane se Order Detail. Guest ko login ka prompt.
- Checkout (Review qadam): "Mere coupons dekhein" -> neeche se list (`showCouponPicker`), har coupon par is cart par lagta hai ya nahi; "Lagayen" se seedha lag jata hai.
- `screens/offers_screen.dart` (Account > Offers, Home > "Aaj ke offers" > Sab dekhein): store chips, grid (`ProductGridCard`: "X% off" badge, countdown pill
  jab 3 din se kam bacha ho), seedha cart mein "+", guest bhi. Countdown har 30 second taza; offer khatam ho to list chupke se dobara aati hai.

## Kaise test karein
1. Server: `python manage.py test app.tests_customer_coupons -v 2` (aur purane `tests_customer_*` bhi).
2. Admin / vendor se do-teen coupons banayein (ek min order wala, ek pehle order wala, ek expiry kal ki), aur vendor app se ek offer.
3. APK (**Build Customer APK**): Account > Mere coupons - Available mein sahi coupons, shartein aur expiry; code dabane par copy.
4. Cart mein maal daal kar Checkout > Review > "Mere coupons dekhein": lagne wale upar, na lagne wale par wajah; "Lagayen" se bachat bill mein.
5. Order place karein - coupon Used tab mein, order dabane par detail. Order cancel karein - Used mein "wapis mil gaya", Available mein dobara.
6. Account > Offers: offer products, "X% off", countdown; store chip se filter; qeemat web / product page ke barabar.
7. Chhote (360dp) aur bare phone par layout, net band par error + "Dobara koshish karein".
