# Server par CORS (zaroori, ek baar)

Web app (jaise https://YOUR-PROJECT.web.app) aur API (https://khanewalconnect.store) alag domain hain,
isliye browser tab tak API calls block karta hai jab tak Django allow na kare.
API Bearer-token use karti hai (cookies nahi), isliye sirf ye origin allow karna kaafi hai.

## Sab se safe tareeqa: env se on/off (.env ya server ka environment)
    CORS_WEB_ORIGINS=https://YOUR-PROJECT.web.app,https://YOUR-PROJECT.firebaseapp.com
Khali / na ho to kuch nahi badalta (purana behaviour).

## 1) pip install django-cors-headers   (requirements.txt me bhi: django-cors-headers>=4.3)
## 2) P1/settings.py me (MIDDLEWARE me SecurityMiddleware ke foran baad, CommonMiddleware se pehle):
    _cors = [o.strip() for o in os.environ.get('CORS_WEB_ORIGINS', '').split(',') if o.strip()]
    if _cors:
        INSTALLED_APPS += ['corsheaders']
        MIDDLEWARE.insert(1, 'corsheaders.middleware.CorsMiddleware')
        CORS_ALLOWED_ORIGINS = _cors
        CORS_URLS_REGEX = r'^/api/customer/.*$'      # sirf customer API
        CORS_ALLOW_HEADERS = ['authorization', 'content-type', 'x-integrity-nonce', 'x-integrity-token']

## Dhyan do
- Agar server par PLAY_INTEGRITY_MODE=enforce hai to web se login / register / order place 403 dega
  (web par Play Integrity token ban hi nahi sakta). off ya monitor par theek chalega.
