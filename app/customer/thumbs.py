"""
Phase V17: small (thumbnail) images for list screens.

Fetching full photos in app lists (products / offers) wastes data and memory. This serves small JPEGs
(`media/thumbs/<size>/...`). The original photo is never changed.
Local file storage: a small JPEG is made on disk.
Cloudinary storage: the link gets a light transformation (f_auto,q_auto,w_<size>,c_limit) so the phone downloads a
small photo instead of the full one (see app/img_optimize.py).
On any problem, the original photo link is returned (never crashes).
"""
import hashlib
import logging
import os

from django.conf import settings

from app.img_optimize import cdn_url

logger = logging.getLogger(__name__)

THUMB_SIZE = 360          # pixels (long side)
THUMB_QUALITY = 78


def thumb_url(field, size=THUMB_SIZE):
    """ImageField -> small photo link (original link if not possible, None if no photo)."""
    if not field:
        return None
    try:
        original = field.url
    except ValueError:
        return None
    try:
        src = field.path                       # NotImplementedError on cloud storage -> original link
        if not os.path.isfile(src):
            return cdn_url(original, size)
        key = hashlib.sha1(field.name.encode('utf-8')).hexdigest()[:20]
        rel = f'thumbs/{size}/{key}.jpg'
        dst = os.path.join(settings.MEDIA_ROOT, *rel.split('/'))
        if not (os.path.isfile(dst) and os.path.getmtime(dst) >= os.path.getmtime(src)):
            from PIL import Image, ImageOps
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            with Image.open(src) as im:
                im = ImageOps.exif_transpose(im)
                if im.mode not in ('RGB', 'L'):
                    bg = Image.new('RGB', im.size, (255, 255, 255))
                    im = im.convert('RGBA')
                    bg.paste(im, mask=im.split()[-1])
                    im = bg
                else:
                    im = im.convert('RGB')
                im.thumbnail((size, size))
                tmp = dst + '.tmp'
                im.save(tmp, 'JPEG', quality=THUMB_QUALITY, optimize=True)
            os.replace(tmp, dst)
        return settings.MEDIA_URL.rstrip('/') + '/' + rel
    except Exception:                         # NotImplementedError (cloud storage), bad photo, permission ...
        logger.debug('thumb fallback for %s', getattr(field, 'name', ''), exc_info=True)
        return cdn_url(original, size)        # Cloudinary -> small light link; any other storage -> original link
