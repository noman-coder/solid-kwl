# Customer App - Phase C14 (Reviews + ratings)

Migration: koi nahi (maujooda `OrderReview`).

## Backend
- `app/customer/views_customer_reviews.py` (naya), routes `app/urls.py` mein:
  - `GET  api/customer/orders/<id>/rate/` - login. Rating ka form: `can_rate`, `rated`, store / rider (naam), ya pehle di hui rating + vendor ka jawab (`review.reply`).
  - `POST api/customer/orders/<id>/rate/` - `{vendor_rating?, vendor_comment?, rider_rating?, rider_comment?}`.
    Sirf apna delivered / invoiced order (warna 409 `not_delivered`; doosre ka order 404). Ek order par ek hi rating (dobara -> 409 `already_rated` + purani rating;
    web se di hui bhi gine jati hai). Stars sirf 1..5 poore number, kam az kam ek rating (warna 400 `no_rating`). Comment 300 harf tak.
    Rider ko rating tabhi jab delivery 'delivered' ho aur rider ho. Store ko push + inbox, rider ko khabar: web wala hi `notify_review` (ab `views_reviews.py` mein, web bhi yahi use karta hai);
    push fail ho to rating save rehti hai.
  - `GET  api/customer/stores/<id>/reviews/?page=` - guest bhi. Average, 5..1 bars (`pct`), reviews (naam chhupa hua 'Hadi K.', vendor ka `reply`), page 15.
    Sirf approved store (warna 404). Sirf store ki rating wale reviews (sirf-rider review nahi).
- Tags (jaise "Tez delivery") alag field nahi: app unhein comment ke shuru mein likh deti hai ("Tez delivery, Sahi packing. Shukriya") - is liye migration nahi.
- Tests: `app/tests_customer_reviews.py`.

## App
- `models/reviews.dart`, `services/api.dart` (`orderRateForm`, `rateOrder`, `storeReviews`), `widgets/stars.dart` (`StarsView`, `StarPicker`).
- `screens/rate_order_screen.dart`: store + rider ko sitare, sitaron ke hisab se tags (acha / bura), comment; "Baad mein" / "Rating bhejein". Bhejte waqt button band (double tap safe).
  Pehle de chuke hon to apni rating aur "Store ka jawab" (sirf dekhne ke liye).
- Order Detail: delivered order par "Order kaisa raha? - Rating dein" card; de chuke hon to "Dekhein". Rating ke baad detail chupke se taza.
- `screens/store_reviews_screen.dart`: Store page ki rating par dabayein -> "Sab reviews dekhein": average, bars, reviews, vendor ka jawab, agla page. Guest bhi.

## Kaise test karein
1. Server: `python manage.py test app.tests_customer_reviews -v 2` (aur purane `tests_customer_*`, `tests_vendor_reviews`, web rating).
2. APK: delivered order kholein -> "Rating dein": sitare chunein, tags, comment, bhejein. Vendor app mein push / review aaye.
3. Dobara order detail: "Aap ne rating de di hai" -> Dekhein. Vendor jawab de to yahan "Store ka jawab" nazar aaye.
4. Web par pehle rating de kar app mein kholein: "Pehle de chuke hain" ki jagah apni rating dikhe.
5. Store page > rating > "Sab reviews dekhein": bars, reviews, naam chhupe hue; 15 se zyada hon to scroll par agla page.
6. Net band: error + "Dobara koshish karein"; chhote (360dp) phone par form theek.
