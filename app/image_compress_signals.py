"""Upload par photo chhoti + halki (WebP) - Cloudinary ki storage / bandwidth bachane ke liye.

Pehle sirf Product ki photo compress hoti thi (app/models/inventory/catalog.py). Baqi photos (store logo / cover,
shop banner, profile pic, delivery / tracking proof, company logo) phone ki poori 3-5 MB ki photo seedhi upload
ho jati thi. Ab nayi upload par ye photos bhi resize + WebP hoti hain.

- Sirf NAYI upload (jo abhi storage mein save nahi hui) compress hoti hai; purani photos ko haath nahi lagta.
- Chhoti photo (width <= limit aur size <= ~200 KB) jyun ki tyun upload hoti hai.
- Pillow na khol sake (GIF / HEIC / kharab file) ya koi bhi masla ho to original file hi upload hoti hai - kabhi crash nahi.
- Model / migration mein koi change nahi (sirf pre_save signal).
"""
import logging
import os
from io import BytesIO

from django.core.files.base import ContentFile
from django.db.models.signals import pre_save

logger = logging.getLogger(__name__)

QUALITY = 80
SKIP_BELOW_BYTES = 200 * 1024

# (app label model name, field, max side in px)
TARGETS = [
    ('VendorProfile', 'logo', 600),
    ('VendorProfile', 'cover_image', 1280),
    ('ShopBanner', 'image', 1600),
    ('CustomerProfile', 'profile_pic', 600),
    ('Employee', 'profile_pic', 600),
    ('CompanyInfo', 'logo', 800),
    ('DeliveryInfo', 'delivery_photo', 1280),
    ('OrderTracking', 'proof_photo', 1280),
]


def compress_image_field(instance, field_name, max_side):
    """Compress a freshly uploaded ImageField file in place. Returns True if the file was replaced."""
    ff = getattr(instance, field_name, None)
    if not ff or getattr(ff, '_committed', True):
        return False                              # no file, or already stored (old photo) - leave it alone
    if getattr(ff, '_compress_done', False):
        return False
    try:
        from PIL import Image, ImageOps

        ff._compress_done = True
        try:
            ff.file.seek(0)
        except Exception:
            pass
        raw = ff.file.read()
        try:
            ff.file.seek(0)
        except Exception:
            pass
        with Image.open(BytesIO(raw)) as im:
            if (im.format or '').upper() == 'GIF':
                return False                      # may be animated - keep as it is
            im = ImageOps.exif_transpose(im)
            if max(im.size) <= max_side and len(raw) <= SKIP_BELOW_BYTES:
                return False                      # already small
            if im.mode not in ('RGB', 'RGBA'):
                im = im.convert('RGBA' if 'transparency' in im.info or im.mode in ('LA', 'PA') else 'RGB')
            im.thumbnail((max_side, max_side), Image.Resampling.LANCZOS)
            buf = BytesIO()
            im.save(buf, format='WEBP', quality=QUALITY, method=4)
        data = buf.getvalue()
        if len(data) >= len(raw) and max(Image.open(BytesIO(raw)).size) <= max_side:
            return False                          # no gain
        base = os.path.splitext(os.path.basename(ff.name))[0] or 'photo'
        ff.save(base + '.webp', ContentFile(data), save=False)
        return True
    except Exception:
        logger.warning('image compress skipped for %s.%s - original is uploaded', type(instance).__name__, field_name,
                       exc_info=True)
        try:
            ff.file.seek(0)
        except Exception:
            pass
        return False


def _make_receiver(field_name, max_side):
    def _receiver(sender, instance, **kwargs):
        if kwargs.get('raw'):
            return
        compress_image_field(instance, field_name, max_side)
    return _receiver


def connect():
    from django.apps import apps
    for model_name, field_name, max_side in TARGETS:
        try:
            model = apps.get_model('app', model_name)
        except LookupError:
            logger.debug('image compress: model %s not found', model_name)
            continue
        pre_save.connect(_make_receiver(field_name, max_side), sender=model, weak=False,
                         dispatch_uid='imgcompress_%s_%s' % (model_name, field_name))


connect()
