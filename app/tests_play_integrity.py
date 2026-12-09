import os
from unittest import mock

from django.test import SimpleTestCase, Client

from app.customer import play_integrity as pi


class FakeResp:
    status_code = 200

    def __init__(self, payload):
        self._p = payload
        self.text = ''

    def json(self):
        return {'tokenPayloadExternal': self._p}


def payload(nonce, **over):
    import time
    p = {
        'requestDetails': {'requestPackageName': 'com.khanewal.customer.app', 'nonce': nonce,
                           'timestampMillis': str(int(time.time() * 1000))},
        'appIntegrity': {'appRecognitionVerdict': 'PLAY_RECOGNIZED'},
        'deviceIntegrity': {'deviceRecognitionVerdict': ['MEETS_DEVICE_INTEGRITY']},
        'accountDetails': {'appLicensingVerdict': 'LICENSED'},
    }
    for k, v in over.items():
        p[k] = v
    return p


class PlayIntegrityTests(SimpleTestCase):
    def _verify(self, **over):
        n = pi.issue_nonce()
        sess = mock.Mock()
        sess.post.return_value = FakeResp(payload(n, **over))
        with mock.patch.object(pi, '_session', return_value=sess):
            return pi.verify('tok', n), n

    def test_good(self):
        (ok, why), _ = self._verify()
        self.assertTrue(ok, why)

    def test_modified_app(self):
        (ok, why), _ = self._verify(appIntegrity={'appRecognitionVerdict': 'UNRECOGNIZED_VERSION'})
        self.assertFalse(ok)

    def test_rooted(self):
        (ok, why), _ = self._verify(deviceIntegrity={'deviceRecognitionVerdict': []})
        self.assertFalse(ok)

    def test_nonce_single_use(self):
        n = pi.issue_nonce()
        self.assertTrue(pi._consume_nonce(n))
        self.assertFalse(pi._consume_nonce(n))

    def test_enforce_blocks_login_without_token(self):
        with mock.patch.dict(os.environ, {'PLAY_INTEGRITY_MODE': 'enforce'}):
            r = Client().post('/api/customer/login/', data='{}', content_type='application/json')
        self.assertEqual(r.status_code, 403)
        self.assertEqual(r.json()['code'], 'integrity')

    def test_off_does_not_block(self):
        with mock.patch.dict(os.environ, {'PLAY_INTEGRITY_MODE': 'off'}):
            r = Client().post('/api/customer/login/', data='{}', content_type='application/json')
        self.assertNotEqual(r.status_code, 403)
