# Customer App - Phase C12 (Wishlist + favorite stores)

Migration: koi nahi (maujooda tables `ShopWishlist` 0055 aur `FavoriteStore` 0056 - web ke wishlist se sync).

## Backend
- `app/customer/views_customer_favorites.py` (naya), routes `app/urls.py` mein (sirf naye `api/customer/...`, purane URL nahi chhede):
  - `GET  api/customer/wishlist/` (`?ids_only=1` sirf ids) / `POST` `{product_id, saved?}` - saved na ho to toggle, true/false se seedha set.
  - `GET  api/customer/favorites/stores/` (`?ids_only=1`, `?lat&lng` faasle ke liye) / `POST` `{store_id, saved?}`.
- Login zaroori (guest ko 401 `code=auth`). Har query sirf `profile.customer` ki; doosre ka data kabhi nahi.
- List mein sirf live cheezen (inactive / rejected product, unapproved store nahi); `hidden_count` batata hai kitne chhupe. Khatam stock: `in_stock=false`,
  `can_add=false`; band store: `store_open=false`. Dil khali karna (saved=false) hamesha chalta hai.
- Naya dil sirf live product / approved store par (warna 404). Hadd web jitni: 200 products, 100 stores (`code=limit`, 409).
- Check + likhna `transaction.atomic` + customer row `select_for_update` mein (do saath taps par duplicate / hadd nahi tootti).
- Tests: `app/tests_customer_favorites.py`.

## App
- `models/favorites.dart`, `services/api.dart` (wishlist / favoriteStores / set... calls).
- `services/favorites_controller.dart`: pasandida ids, foran badalta hai (optimistic), server ghalti de to wapas; ek id par double tap safe; `AppState.favorites`
  (login par load, logout / session khatam par saaf).
- `widgets/fav_heart.dart`: dil ka button + `toggleFavorite` (guest ko "Login zaroori hai" prompt, nikalne par "Wapas" undo).
  Lagaya: product grid card, Home mini card, Store page ka product, store card, Product page AppBar, Store page AppBar.
- `screens/favorites_screen.dart` (Account > Pasandida): Products / Stores tab, pull-to-refresh, skeleton, error + retry, khali halat.
  `widgets/wishlist_tile.dart`: seedha cart mein dalna (stock / store band par badge, button band).
- `widgets/favorite_stores_strip.dart`: Home par "Pasandida stores" ki patti (sirf login + jab koi store ho; fail ho to chupchap gayab).

## Kaise test karein
1. Server: `python manage.py test app.tests_customer_favorites -v 2` (aur purane `tests_customer_*` bhi).
2. APK banayein (**Build Customer APK**), login karein. Kisi product aur store ke dil par dabayein - dil laal ho, Account > Pasandida mein dono dikhein.
3. Web (`/shop/favorites/`, `/shop/favorite-stores/`) kholein - wahi products / stores. Web se ek hatayein, app mein pull-to-refresh - wo bhi hat jaye.
4. Pasandida product se "+" dabayein - cart mein aaye. Khatam stock / band store wale par badge aur button band. Dil dabane par item hate, "Wapas" se laut aaye.
5. Logout karke (guest) dil dabayein - "Login zaroori hai" prompt; login ke baad wohi cheez pasandida ho. Doosre customer ke account mein aap ka pasandida na dikhe.
