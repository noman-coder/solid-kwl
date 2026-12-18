"""Cloudinary image delivery helpers (bandwidth saver).

`cdn_url(url, width)` - Cloudinary photo link ko chhota / halka version bana deta hai:
    https://res.cloudinary.com/<cloud>/image/upload/v123/media/products/a.webp
 -> https://res.cloudinary.com/<cloud>/image/upload/f_auto,q_auto,w_400,c_limit/v123/media/products/a.webp

- f_auto : browser / phone ke hisab se sab se halka format (WebP / AVIF)
- q_auto : quality khud (nazar na aane wala farq, size kam)
- w_N,c_limit : width N se bari na ho; chhoti photo ko bara NAHI karta (original kabhi change nahi hoti)

Safe: Cloudinary ka link na ho (local storage / dusra CDN / khali / non-image) to link jyun ka tyun wapas.
Pehle se transformation laga ho to dobara nahi lagta. Koi bhi masla ho to original link wapas.
Django import nahi karta, is liye kahin bhi (templates, API views, tests) use ho sakta hai.
"""
import re

_UPLOAD = '/image/upload/'
_TRANSFORM_SEG = re.compile(r'^[a-z]{1,3}_[^/]*$')       # w_400 / f_auto,q_auto,w_400 ...
_MAX_WIDTH = 4000


def is_cloudinary_image(url):
    return isinstance(url, str) and 'res.cloudinary.com' in url and _UPLOAD in url


def cdn_url(url, width=None):
    """Cloudinary image URL -> optimized URL. Anything else is returned unchanged."""
    try:
        if not is_cloudinary_image(url):
            return url
        head, tail = url.split(_UPLOAD, 1)
        first = tail.split('/', 1)[0]
        if _TRANSFORM_SEG.match(first):                  # already has a transformation - do not stack another one
            return url
        parts = ['f_auto', 'q_auto']
        if width:
            w = max(16, min(int(width), _MAX_WIDTH))
            parts += ['w_%d' % w, 'c_limit']
        return head + _UPLOAD + ','.join(parts) + '/' + tail
    except Exception:
        return url
