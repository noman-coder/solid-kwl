# Customer App - Phase C8-B (Checkout + order place, app)

Sirf app (Flutter). Backend / migration koi nahi: C8-A ki API (`checkout/`, `coupon/apply|remove/`, `orders/place/`) use hoti hai.

## Nayi / badli files (`customer_app/lib/`)

| File | Kaam |
|---|---|
| `models/checkout.dart` | `CheckoutData`, `CheckoutAddress`, `DeliveryOption`, `PaymentMethod`, `CouponInfo`, `CheckoutBill`, `CouponResult`, `PlacedOrder`, `PlaceResult` (safe parse) |
| `services/api.dart` | `checkout()`, `couponApply()`, `couponRemove()`, `placeOrder()` |
| `screens/checkout_screen.dart` | 4 qadam: Address -> Delivery -> Payment -> Review (items, coupon box, bill, "Order karein") |
| `screens/order_success.dart` | Success screen: order no (copy), andaza waqt, rakam, payment ka paigham, "Track karein", "Shopping jari rakhein" |
| `screens/cart_tab.dart` | "Checkout karein" ab CheckoutScreen kholta hai (login na ho to pehle login); wapas aane par cart taza |

## Kaise kaam karta hai
- Hisaab sab server ka: har cheez badalne par (address / delivery / coupon) checkout dobara server se aata hai. App khud rakam nahi nikalti.
- **Double order nahi**: "Order karein" dabte hi button band (spinner). App ek `idempotency_key` banati hai aur jab tak jawab na aaye
  ya net toote, **wahi key** dobara bhejti hai. Net toot jaye to saaf paigham aata hai aur dobara dabane par wahi order milta hai
  (server `duplicate: true`), naya nahi banta. Server ke saaf inkar (stock, coupon, cart...) par key badal jati hai.
- App `expected_total` bhejti hai: qeemat badal gayi ho to order nahi banta, naya total dikha kar customer se dobara poochha jata hai.
- Order OTP: agar server (`ORDER_OTP_REQUIRED`) maange to pehle OtpScreen, phir order.
- Coupon sirf Review qadam par: code likh kar "Lagayen"; lag jaye to hara card (bachat) + "Hatayen". Ghalat / expire / limit par wajah likhi aati hai.
- Payment: sirf wohi jo server de (COD hamesha; JazzCash / EasyPaisa jab company number ho, number copy ho sakta hai).
- Back button: pehle pichla qadam, phir screen. Order place hote waqt back band.
- Chhote phone / bade text size: labels `maxLines` + ellipsis, content `ContentWidth`, skeleton / error + retry / pull-to-refresh.

## Abhi baqi (agle phase)
- Naya address checkout se add karna: C15 (Account). Registration par ek address ban jata hai, wahi chal jata hai.
- "Track karein" Orders tab kholta hai; order ki list / detail C9, live tracking C10.

## Kaise test karein (5 steps)
1. GitHub Action `Build Customer APK` chalayein, APK install karein. Login karke store se item cart mein dalein.
2. Cart tab > "Checkout karein": 4 qadam chalayein, har qadam par total neeche dikhe, Review par bill web checkout ke barabar.
3. Coupon: sahi code se bachat dikhe, ghalat / expire par saaf wajah; "Hatayen" se wapas.
4. "Order karein" ko tez tez 2-3 dafa dabayein (ya net band karke dabayein, phir net khol kar dobara): web admin mein sirf **ek** order, success screen par order number.
5. Stock 0 / store band karke dobara koshish: saaf paigham, order nahi. Chhote aur bade phone par layout dekhein.
