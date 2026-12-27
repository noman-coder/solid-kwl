"""Safe handling of user uploads.

1. check_chat_attachment(): only real images and PDF files are accepted in support chat.
2. safe_media(): serves /media/. Anything that is not a picture, PDF, audio or video is sent as a
   download, so an uploaded HTML / script file can never run as a page of this website.
"""
import os

from django.views.static import serve
from PIL import Image

_IMAGE_EXT = {'.jpg', '.jpeg', '.png', '.gif', '.webp'}
_INLINE_EXT = _IMAGE_EXT | {'.bmp', '.ico', '.pdf', '.mp3', '.m4a', '.ogg', '.wav', '.mp4', '.webm'}


def check_chat_attachment(f):
    """Returns an error message, or None if the file is allowed."""
    ext = os.path.splitext(f.name or '')[1].lower()
    bad = 'Only pictures (JPG, PNG, GIF, WEBP) and PDF files can be attached.'
    try:
        if ext == '.pdf':
            return None if f.read(5) == b'%PDF-' else bad
        if ext in _IMAGE_EXT:
            Image.open(f).verify()
            return None
        return bad
    except Exception:
        return bad
    finally:
        f.seek(0)


def safe_media(request, path, document_root=None):
    response = serve(request, path, document_root=document_root)
    response['X-Content-Type-Options'] = 'nosniff'
    ext = os.path.splitext(path)[1].lower()
    if ext not in _INLINE_EXT:
        # SVG keeps its type so that <img> logos still show; opening it directly only downloads it.
        if ext != '.svg':
            response['Content-Type'] = 'application/octet-stream'
        response['Content-Disposition'] = 'attachment'
        response['Content-Security-Policy'] = "sandbox; default-src 'none'"
    return response
