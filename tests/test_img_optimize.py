"""Pure tests (no Django DB) for app/img_optimize.py - Cloudinary light-image links."""
import unittest

from app.img_optimize import cdn_url, is_cloudinary_image

U = 'https://res.cloudinary.com/demo/image/upload/v123/media/products/a.webp'


class CdnUrlTests(unittest.TestCase):
    def test_adds_width_and_auto(self):
        self.assertEqual(
            cdn_url(U, 400),
            'https://res.cloudinary.com/demo/image/upload/f_auto,q_auto,w_400,c_limit/v123/media/products/a.webp')

    def test_without_width_only_auto(self):
        self.assertIn('/upload/f_auto,q_auto/v123/', cdn_url(U))
        self.assertNotIn('w_', cdn_url(U))

    def test_not_stacked_twice(self):
        once = cdn_url(U, 400)
        self.assertEqual(cdn_url(once, 200), once)

    def test_local_and_other_links_unchanged(self):
        for u in ('/media/products/a.png', 'https://cdn.example.com/products/c.png', '', None,
                  'https://res.cloudinary.com/demo/raw/upload/v1/a.pdf'):
            self.assertEqual(cdn_url(u, 400), u)

    def test_is_cloudinary_image(self):
        self.assertTrue(is_cloudinary_image(U))
        self.assertFalse(is_cloudinary_image('/media/a.png'))

    def test_width_is_clamped(self):
        self.assertIn('w_4000,', cdn_url(U, 99999))
        self.assertIn('w_16,', cdn_url(U, 1))


if __name__ == '__main__':
    unittest.main()
