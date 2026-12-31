"""
Store QR poster (PNG):
  store ka naam + number, store ka QR, Urdu caption, Play Store ka bara QR, neeche company ka number / email.

Store QR scan karne par store ka page khulta hai (jin ke phone par Customer app hai un ke liye app, baqi ke liye website).
Urdu: Jameel Noori Nastaleeq (app/assets/fonts). Huroof jorne ke liye Pillow mein "raqm" chahiye (Linux wheels mein hota hai).
"""
import io
import logging
import os
import re
import tempfile
import zipfile
from functools import lru_cache

import qrcode
from django.conf import settings
from django.urls import reverse
from django.utils.text import slugify
from PIL import Image, ImageDraw, ImageFont, ImageOps, features

from ..models import CompanyInfo

logger = logging.getLogger(__name__)

WIDTH, HEIGHT = 1080, 1920
ORANGE = '#E8590C'
NAVY = '#0B3A78'
PLAY_URL = 'https://play.google.com/store/apps/details?id=com.khanewal.customer.app'
OFFERED_BY = 'Offered by Khanewal Connect Store'
CAPTION_UR = 'گھر بیٹھے ہمارے اسٹور سے کچھ بھی منگوائیں'
STORE_HINT_UR = 'آرڈر کرنے کے لیے اسکین کریں'

URDU_FONT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                         'assets', 'fonts', 'JameelNooriNastaleeqKasheeda.ttf')
_FONTS = (
    '/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf',   # Linux
    'C:/Windows/Fonts/arialbd.ttf',
)
_ARABIC = re.compile('[\u0600-\u06ff\u0750-\u077f\ufb50-\ufdff\ufe70-\ufeff]')


def store_url(profile):
    """Public https link. Request ke host se nahi banate: tunnel ke peeche wo ghalat ho sakta hai."""
    base = getattr(settings, 'PUBLIC_SITE_URL', '') or 'https://khanewalconnect.store'
    return base.rstrip('/') + reverse('store_detail', args=[profile.pk])


def local_phone(number):
    """+923001234567 / 923001234567 -> 03001234567 (baqi jaisa hai waisa)."""
    n = re.sub(r'[\s-]', '', str(number or ''))
    m = re.fullmatch(r'(?:\+|00)?92(3\d{9})', n)
    return '0' + m.group(1) if m else str(number or '').strip()


def _font(text, size):
    """Urdu likhai ke liye Nastaleeq, baqi ke liye bold sans."""
    for path in ((URDU_FONT,) if _ARABIC.search(text) else ()) + _FONTS:
        if os.path.exists(path):
            return ImageFont.truetype(path, size)
    return ImageFont.load_default(size)


def _kw(text):
    if _ARABIC.search(text) and features.check('raqm'):
        return {'direction': 'rtl', 'language': 'ur'}
    return {}


def _width(draw, text, size):
    return draw.textlength(text, font=_font(text, size), **_kw(text))


def _center(draw, y, text, size, fill, max_width=WIDTH - 90, min_size=20):
    """Ek line, beech mein; lambi ho to font chhota, phir bhi na aaye to '...'."""
    while size > min_size and _width(draw, text, size) > max_width:
        size -= 2
    if _width(draw, text, size) > max_width:
        while text and _width(draw, text + '...', size) > max_width:
            text = text[:-1]
        text += '...'
    font, kw = _font(text, size), _kw(text)
    left, top, right, bottom = draw.textbbox((0, 0), text, font=font, **kw)
    draw.text((WIDTH / 2 - (left + right) / 2, y - (top + bottom) / 2), text, font=font, fill=fill, **kw)


def _name_lines(draw, name, size, max_width):
    """Naam 1 line mein; bara ho to 2 barabar si lines."""
    words = name.split()
    if _width(draw, name, 80) <= max_width or len(words) < 2:
        return [name]
    splits = [(' '.join(words[:i]), ' '.join(words[i:])) for i in range(1, len(words))]
    return list(min(splits, key=lambda p: max(_width(draw, p[0], size), _width(draw, p[1], size))))


def _logo(profile, size):
    """Store ka logo gol kata hua; logo na ho (ya khul na sake) to None."""
    if not profile.logo:
        return None
    try:
        with profile.logo.open('rb') as f:
            raw = ImageOps.exif_transpose(Image.open(f)).convert('RGBA')
        white = Image.new('RGBA', raw.size, 'white')
        img = ImageOps.fit(Image.alpha_composite(white, raw).convert('RGB'), (size, size), Image.LANCZOS)
    except Exception:
        logger.warning('store QR: logo could not be read (vendor profile %s)', profile.pk, exc_info=True)
        return None
    mask = Image.new('L', (size * 4, size * 4), 0)
    ImageDraw.Draw(mask).ellipse((0, 0, size * 4 - 1, size * 4 - 1), fill=255)
    return img, mask.resize((size, size), Image.LANCZOS)


@lru_cache(maxsize=8)
def _qr(data, side):
    qr = qrcode.QRCode(error_correction=qrcode.constants.ERROR_CORRECT_M, border=4, box_size=10)
    qr.add_data(data)
    qr.make(fit=True)
    code = qr.make_image(fill_color='black', back_color='white').get_image().convert('RGB')
    return code.resize((side, side), Image.NEAREST)


def company_contact():
    company = CompanyInfo.objects.first()
    if not company:
        return ''
    parts = [local_phone(company.contact_number), (company.email or '').strip()]
    return '   |   '.join(p for p in parts if p)


def poster_png(profile, contact=None):
    """PNG bytes. contact: company ka number / email (zip banate waqt ek hi baar parha jata hai)."""
    canvas = Image.new('RGB', (WIDTH, HEIGHT), 'white')
    draw = ImageDraw.Draw(canvas)

    # ---- upar: logo (ho to), bara naam, number
    draw.rectangle((0, 0, WIDTH, 450), fill=ORANGE)
    logo = _logo(profile, 130)
    if logo:
        x = (WIDTH - 130) // 2
        draw.ellipse((x - 8, 17, x + 138, 163), fill='white')
        canvas.paste(logo[0], (x, 25), logo[1])
    name = ' '.join(profile.business_name.split()) or 'Store'
    middle = 265 if logo else 200
    size = 92 if logo else 110
    lines = _name_lines(draw, name, size, WIDTH - 90)
    if len(lines) == 2:
        size = min(size, 84)
    gap = size + 16
    for i, line in enumerate(lines):
        _center(draw, middle + (i - (len(lines) - 1) / 2) * gap, line, size, 'white', min_size=44)
    phone = local_phone(getattr(profile.vendor, 'contact_number', ''))
    if phone:
        _center(draw, 400, phone, 60, 'white')

    # ---- store ka QR
    canvas.paste(_qr(store_url(profile), 560), ((WIDTH - 560) // 2, 460))
    _center(draw, 1042, STORE_HINT_UR, 50, NAVY)

    # ---- Urdu caption
    draw.rectangle((0, 1095, WIDTH, 1245), fill=NAVY)
    _center(draw, 1170, CAPTION_UR, 68, 'white')

    # ---- Play Store ka bara QR
    canvas.paste(_qr(PLAY_URL, 450), ((WIDTH - 450) // 2, 1255))
    _center(draw, 1738, 'Download the app now from Google Play Store', 40, NAVY)

    # ---- neeche chhoti line
    draw.rectangle((0, 1785, WIDTH, HEIGHT), fill=ORANGE)
    contact = company_contact() if contact is None else contact
    _center(draw, 1830 if contact else 1852, OFFERED_BY, 36, 'white')
    if contact:
        _center(draw, 1882, contact, 32, 'white')

    out = io.BytesIO()
    canvas.save(out, 'PNG')
    return out.getvalue()


def posters_zip(profiles):
    """Saare posters ek zip mein. Returns (file object, count, failed names)."""
    out = tempfile.SpooledTemporaryFile(max_size=20 * 1024 * 1024)
    contact, count, failed = company_contact(), 0, []
    with zipfile.ZipFile(out, 'w', zipfile.ZIP_STORED) as z:
        for profile in profiles:
            try:
                png = poster_png(profile, contact)
            except Exception:
                logger.exception('store QR: poster failed (vendor profile %s)', profile.pk)
                failed.append(f'{profile.pk}: {profile.business_name}')
                continue
            name = slugify(profile.business_name, allow_unicode=True) or 'store'
            z.writestr(f'{name}-{profile.pk}-qr.png', png)
            count += 1
        if failed:
            z.writestr('FAILED.txt', 'In stores ka poster nahi bana:\n' + '\n'.join(failed))
    out.seek(0)
    return out, count, failed
