# Customer App - Phase C8-A (Checkout + coupon + order place, backend)

Sirf backend. **Migration 0068 (additive, sirf 1 nayi table `CustomerOrderKey`)**. Pichli migration 0067 (category_shop_sort).
Agli migration (C16) ab **0069** hogi.
Purani web portal / rider / vendor API nahi chhedi: sirf nayi `api/customer/...` routes. `place_order` (web view) jyun ka tyun.

> Plan mein C8 par "Database: koi nahi" likha tha. Magar double-order se bachne ke liye har order ki key yaad rakhni hoti hai
> (web ko iski zaroorat nahi, wahan session hai), is liye ek chhoti additive table. Koi purani table / column nahi chhui.

## Backend

Nayi file `app/customer/views_customer_checkout.py`, model `app/models/trade/customer_order_key.py`,
migration `app/migrations/0068_customer_order_key.py`, `app/urls.py` mein 4 routes, tests `app/tests_customer_checkout.py`.
Jawab `Cache-Control: no-store`. Sab login zaroori.

| Route | Kaam |
|---|---|
| `GET api/customer/checkout/?delivery_type=&coupon=&address_id=` | addresses, delivery options, payment options, coupon, bill, otp ka haal, `can_place` + wajah |
| `POST coupon/apply/` `{code, delivery_type?, address_id?}` | coupon parkho. Throttle: 10 koshish / 10 minute (web wala hi `_throttled`) |
| `POST coupon/remove/` `{delivery_type?, address_id?}` | coupon ke baghair bill |
| `POST orders/place/` `{idempotency_key, address_id, delivery_type, payment_method, coupon?, expected_total?}` | order banao |

Web ka logic reuse (naya nahi): `build_cart` (C7: qeemat / stock / `can_checkout`), `calculate_cart_data`, `store_orders`
(`validate_cart_for_order`, `store_order_fields`, `notify_vendor_new_order`, `email_new_order`, `notify_admins`),
`coupons.evaluate` / `apply_to_new_order`, `payment_options.get_payment_options`, `is_order_verified` (OTP rule).

### Farq jo app ki wajah se zaroori the
- **Coupon**: session nahi, is liye har request mein `coupon` code (checkout GET / place). Server par kuch save nahi hota.
- **Delivery address**: web mein order ka alag address column nahi, vendor / rider `customer.address` dekhte hain. Is liye order par chuna
  hua address `customer.address` aur default address ban jata hai (web `update_delivery_address` jaisa) + order `notes` mein likha jata hai.
- **Idempotency**: `idempotency_key` (8-64 haroof / ginti / `-` / `_`). Wahi key dobara aaye to naya order nahi, pehla order wapas
  (`duplicate: true`, status 200). Key per customer unique.

### Order place ke rules (sab `transaction.atomic` mein)
1. Customer ki profile row `select_for_update` (do tap / do phone ek saath = ek hi order).
2. Key pehle se ho -> pehla order. 3. OTP (agar `ORDER_OTP_REQUIRED` on aur customer trusted nahi) -> 403 `otp_required`.
4. Address sirf apna (doosre ka / ghalat -> 404 `address_not_found`; na ho -> 400 `no_address`).
5. Cart row lock; cart khali -> 409 `empty_cart`; `can_checkout` false / store band / minimum order -> 409 `cart_invalid`.
6. Coupon ghalat / limit poori -> 409 `coupon_invalid` (order nahi banta).
7. `expected_total` bheja ho aur qeemat badli ho -> 409 `price_changed` + naya `checkout` (customer dekh kar dobara order de).
8. Stock: warehouse ke `Inventory` rows lock, kam ho -> 409 `out_of_stock`.
9. Web wali 30 second ki hifazat: pending order abhi abhi bana ho -> 409 `duplicate_recent`.
10. Order + items, coupon redeem (limit lock ke sath), key save, cart saaf, `record_successful_order`.
11. Commit ke baad (try/except, order kabhi nahi rukta): vendor ko notification + push, admin bell, vendor/admin email, customer email.

Payment: sirf `get_payment_options` ke methods (COD hamesha, JazzCash / EasyPaisa jab company settings mein number ho); warna 400 `bad_payment`.
Online method ka matlab web jaisa hi: customer number par khud payment bhejta hai (gateway nahi).

### Jaan boojh kar nahi kiya
- `shop_traffic.log_order` (web funnel analytics) app order par nahi chalta: us ko browser session chahiye.
- Web ka WhatsApp confirmation call nahi liya: web mein us ka argument order `WhatsAppSender.send_order_confirmation` se mel nahi khata
  (try/except mein chup-chap fail hota hai). Is ko alag theek karna behtar hai.

## App

Koi nahi (C8-B mein: checkout steps, bill, place order button, success screen).

## Kaise test karein (5 steps)

1. `python manage.py migrate` (0068) phir `python manage.py test app.tests_customer_checkout app.tests_customer_cart -v 2`.
2. Token le kar cart mein item dalein, `GET /api/customer/checkout/` : bill web checkout ke barabar, `can_place: true`.
3. `POST coupon/apply/` sahi code se discount, ghalat / expire code par saaf paigham; 11vi koshish par 429.
4. `POST orders/place/` do dafa **wahi** `idempotency_key` se: dono jawab mein ek hi `order.id`, web admin mein ek hi order.
5. Vendor panel mein order `pending` dikhe; stock 0 karke place karein to 409 aur order na bane.
