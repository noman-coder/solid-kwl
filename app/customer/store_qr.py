"""
Store QR poster (PNG): store logo + naam + QR. QR scan karne par store ka page khulta hai
(jin ke phone par Customer app hai un ke liye app, baqi ke liye website).
Neeche chhota QR: Google Play se Customer app download karne ke liye.

Server par koi nayi library nahi chahiye: Pillow + qrcode pehle se requirements mein hain.
"""
import io
import logging
import os

import qrcode
from django.conf import settings
from django.urls import reverse
from PIL import Image, ImageDraw, ImageFont, ImageOps

logger = logging.getLogger(__name__)

WIDTH, HEIGHT = 1080, 1650
PLAY_URL = 'https://play.google.com/store/apps/details?id=com.khanewal.customer.app'
FOOTER_TOP = 1350
ORANGE = '#E8590C'
NAVY = '#0B3A78'
_FONTS = (
    '/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf',   # Linux (Urdu / Arabic huroof bhi)
    'C:/Windows/Fonts/arialbd.ttf',
)


def store_url(profile):
    """Public https link. Request ke host se nahi banate: tunnel ke peeche wo ghalat ho sakta hai."""
    base = getattr(settings, 'PUBLIC_SITE_URL', '') or 'https://khanewalconnect.store'
    return base.rstrip('/') + reverse('store_detail', args=[profile.pk])


def _font(size):
    for path in _FONTS:
        if os.path.exists(path):
            return ImageFont.truetype(path, size)
    return ImageFont.load_default(size)


def _wrap(draw, text, font, max_width):
    lines, line = [], ''
    for word in text.split():
        trial = f'{line} {word}'.strip()
        if draw.textlength(trial, font=font) <= max_width:
            line = trial
            continue
        if line:
            lines.append(line)
        line = word
    if line:
        lines.append(line)
    return lines


def _fit_name(draw, name, max_width):
    """Naam zyada se zyada 2 lines mein: font chhota karte jao; phir bhi na aaye to '...'."""
    for size in range(72, 39, -4):
        font = _font(size)
        lines = _wrap(draw, name, font, max_width)
        if len(lines) <= 2 and all(draw.textlength(x, font=font) <= max_width for x in lines):
            return font, lines
    font = _font(40)
    lines = _wrap(draw, name, font, max_width)[:2] or ['Store']
    out = []
    for i, line in enumerate(lines):
        cut = draw.textlength(line, font=font) > max_width or (i == 1 and ' '.join(lines) != name)
        if cut:
            while line and draw.textlength(line + '...', font=font) > max_width:
                line = line[:-1]
            line += '...'
        out.append(line)
    return font, out


def _icon(profile, size):
    """Store ka logo gol kata hua; logo na ho (ya khul na sake) to naam ka pehla harf."""
    mask = Image.new('L', (size * 4, size * 4), 0)
    ImageDraw.Draw(mask).ellipse((0, 0, size * 4 - 1, size * 4 - 1), fill=255)
    mask = mask.resize((size, size), Image.LANCZOS)

    img = None
    if profile.logo:
        try:
            with profile.logo.open('rb') as f:
                raw = ImageOps.exif_transpose(Image.open(f)).convert('RGBA')
            white = Image.new('RGBA', raw.size, 'white')
            img = ImageOps.fit(Image.alpha_composite(white, raw).convert('RGB'), (size, size), Image.LANCZOS)
        except Exception:
            logger.warning('store QR: logo could not be read (vendor profile %s)', profile.pk, exc_info=True)
    if img is None:
        img = Image.new('RGB', (size, size), NAVY)
        letter = (profile.business_name.strip()[:1] or 'S').upper()
        ImageDraw.Draw(img).text((size / 2, size / 2), letter, font=_font(size // 2), fill='white', anchor='mm')
    return img, mask


def _qr(data, side):
    qr = qrcode.QRCode(error_correction=qrcode.constants.ERROR_CORRECT_M, border=4, box_size=10)
    qr.add_data(data)
    qr.make(fit=True)
    code = qr.make_image(fill_color='black', back_color='white').get_image().convert('RGB')
    return code.resize((side, side), Image.NEAREST)


def _play_footer(canvas, draw):
    """Neeche ki patti: baen taraf likhai, daen taraf Play Store ka chhota QR."""
    draw.rectangle((0, FOOTER_TOP, WIDTH, HEIGHT), fill=ORANGE)
    side = 240
    x, y = WIDTH - side - 45, FOOTER_TOP + (HEIGHT - FOOTER_TOP - side) // 2
    canvas.paste(_qr(PLAY_URL, side), (x, y))
    middle = FOOTER_TOP + (HEIGHT - FOOTER_TOP) // 2
    for text, size, dy in (('Download the app now', 56, -38), ('from Google Play Store', 46, 42)):
        font = _font(size)
        while size > 24 and draw.textlength(text, font=font) > x - 80:
            size -= 2
            font = _font(size)
        draw.text((45, middle + dy), text, font=font, fill='white', anchor='lm')


def poster_png(profile):
    """PNG bytes."""
    canvas = Image.new('RGB', (WIDTH, HEIGHT), 'white')
    draw = ImageDraw.Draw(canvas)
    draw.rectangle((0, 0, WIDTH, 300), fill=ORANGE)
    draw.text((WIDTH / 2, 95), 'Khanewal Connect', font=_font(56), fill='white', anchor='mm')

    size = 260
    x, y = (WIDTH - size) // 2, 170
    draw.ellipse((x - 10, y - 10, x + size + 10, y + size + 10), fill='white')
    icon, mask = _icon(profile, size)
    canvas.paste(icon, (x, y), mask)

    name = ' '.join(profile.business_name.split()) or 'Store'
    font, lines = _fit_name(draw, name, WIDTH - 120)
    top = 500
    for i, line in enumerate(lines):
        draw.text((WIDTH / 2, top + i * 86), line, font=font, fill=NAVY, anchor='mm')

    side = 600
    canvas.paste(_qr(store_url(profile), side), ((WIDTH - side) // 2, 640))

    draw.text((WIDTH / 2, 1290), 'Scan karein aur order karein', font=_font(48), fill=NAVY, anchor='mm')
    _play_footer(canvas, draw)

    out = io.BytesIO()
    canvas.save(out, 'PNG', optimize=True)
    return out.getvalue()
