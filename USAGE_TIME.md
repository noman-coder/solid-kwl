# Usage Time (kaun user App / Web par roz kitni der raha)

Menu: People -> Usage Time   (URL: /usage-report/, permission: view_analytics)

## Kaise ginta hai
- Customer, vendor aur rider app: jab app SCREEN PAR KHULI ho, har 30 second `/api/<role>/usage/ping/`.
  App minimize / band / phone lock = koi ping nahi (background mein kuch nahi jata, Play policy theek).
- Web (shop, vendor portal, rider portal, ERP staff, shareholder): login user ke har HTML page mein chhota script
  (UsagePingMiddleware) jo tab screen par ho aur pichhle 2 minute mein koi harkat hui ho tab `/usage/ping/` bhejta hai.
- Server do ping ke darmiyan ka asal waqt jodta hai (max 75 sec). 2 tab khule hon to waqt double nahi hota.
  75 sec se lamba waqfa = naya session.
- Usage ping session timeout (auto logout) ko zinda NAHI rakhta.

## Report
- Aaj / 7 / 30 / 90 din ya apni dates, Role (customer/vendor/rider/staff/shareholder), Platform (app/web), user search.
- Har user: App time, Web time, Kul, kitne din aaya, avg per din, sessions, akhri dafa. User par click = 30 din din-ba-din.
- CSV (Excel mein khulta hai) export.

## Database safety
- Migration `0070_user_daily_usage`: sirf CreateModel (1 naya table `UserDailyUsage`). Koi purana table/column
  change, rename ya drop nahi. Koi RunSQL / RunPython nahi.
- Account delete par sirf USI user ki usage rows hatti hain (Play Store data-deletion rule). Customer ka User delete hota
  hai (CASCADE), vendor/rider ke liye `_close_login` mein delete.

## Play Store (customer app 1.0.3+20)
- Privacy policy mein "App and website usage time" add ho gaya.
- Play Console > Data safety: "App activity -> App interactions" = Collected, purpose "Analytics",
  not shared, user can request deletion.
