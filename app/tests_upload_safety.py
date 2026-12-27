import io

from django.core.files.base import ContentFile
from django.core.files.storage import default_storage
from django.core.files.uploadedfile import SimpleUploadedFile
from django.test import Client, SimpleTestCase
from PIL import Image

from app.upload_safety import check_chat_attachment


def png():
    b = io.BytesIO()
    Image.new('RGB', (4, 4)).save(b, 'PNG')
    return b.getvalue()


class UploadSafetyTests(SimpleTestCase):
    def test_only_real_pictures_and_pdf(self):
        self.assertIsNone(check_chat_attachment(SimpleUploadedFile('a.png', png())))
        self.assertIsNone(check_chat_attachment(SimpleUploadedFile('a.pdf', b'%PDF-1.4 x')))
        for name in ('a.html', 'a.svg', 'a.js', 'fake.png', 'fake.pdf', 'noext'):
            self.assertIsNotNone(check_chat_attachment(SimpleUploadedFile(name, b'<p>x</p>')), name)

    def test_media_never_opens_html_as_a_page(self):
        for name, data, inline in (('zz_t.html', b'<p>x</p>', False), ('zz_t.svg', b'<svg/>', False),
                                   ('zz_t.png', png(), True)):
            saved = default_storage.save('chat_attachments/' + name, ContentFile(data))
            try:
                r = Client().get('/media/' + saved)
                self.assertEqual(r.status_code, 200)
                self.assertEqual(r['X-Content-Type-Options'], 'nosniff')
                self.assertEqual(r.get('Content-Disposition', '').startswith('attachment'), not inline, name)
                if name.endswith('.html'):
                    self.assertEqual(r['Content-Type'], 'application/octet-stream')
                b''.join(r.streaming_content)
            finally:
                default_storage.delete(saved)
