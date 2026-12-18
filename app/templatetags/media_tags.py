"""Template filter for light Cloudinary images.

    {% load media_tags %}
    <img src="{{ product.image.url|cdn:400 }}">

Non-Cloudinary links (local storage) are left exactly as they are.
"""
from django import template

from app.img_optimize import cdn_url

register = template.Library()


@register.filter(name='cdn')
def cdn(url, width=None):
    try:
        width = int(width) if width not in (None, '') else None
    except (TypeError, ValueError):
        width = None
    return cdn_url(url, width)
