"""Deploy ke waqt Play Integrity ki SERVER-side setting jaanchta hai aur natija ntfy par bhejta hai.

Yeh asli phone token nahi jaanch sakta (woh sirf app se aata he). Yeh yeh dekhta he:
  - service account JSON sahi he?  - Google se access token milta he?
  - Play Integrity API us project mein on he aur package ke liye ijazat he?
Kuch fail ho to deploy NAHI rukta (hamesha exit 0). Natija log mein aur ntfy par.
"""
import base64
import json
import os
import sys

import requests

TOPIC = (os.environ.get('PLAY_INTEGRITY_NTFY_TOPIC') or '').strip()
PKG = (os.environ.get('PLAY_INTEGRITY_PACKAGE') or 'com.khanewal.customer.app').strip()
MODE = (os.environ.get('PLAY_INTEGRITY_MODE') or 'off').strip().lower()
SCOPE = 'https://www.googleapis.com/auth/playintegrity'


def notify(title, text, ok):
    print(f'[{title}]\n{text}')
    if not TOPIC:
        return
    try:
        requests.post('https://ntfy.sh/' + TOPIC, data=text.encode('utf-8'), timeout=8,
                      headers={'Title': title, 'Priority': 'default' if ok else 'high',
                               'Tags': 'white_check_mark' if ok else 'warning'})
    except Exception as e:
        print('ntfy nahi gaya:', e)


def load_info():
    for name in ('PLAY_INTEGRITY_SERVICE_ACCOUNT_JSON', 'FCM_SERVICE_ACCOUNT_JSON'):
        raw = (os.environ.get(name) or '').strip()
        if not raw:
            continue
        try:
            if not raw.startswith('{'):
                raw = base64.b64decode(raw).decode('utf-8')
            info = json.loads(raw)
            if info.get('type') == 'service_account':
                return name, info
        except Exception:
            return name, None
    return None, None


def main():
    head = f'mode={MODE}\npackage={PKG}\n'
    if MODE == 'off':
        notify('Integrity setup check', head + 'MODE=off, jaanch chhod di.', True)
        return
    name, info = load_info()
    if not info:
        notify('Integrity setup check FAIL', head + f'service account JSON nahi mila / kharab ({name or "dono secret khali"}).', False)
        return
    head += f'secret={name}\nservice_account={info.get("client_email")}\ncloud_project={info.get("project_id")}\n'
    if name != 'PLAY_INTEGRITY_SERVICE_ACCOUNT_JSON':
        head += 'NOTE: FCM wala account istemal ho raha he; Play Console mein link project se alag ho sakta he.\n'
    try:
        from google.auth.transport.requests import AuthorizedSession
        from google.oauth2 import service_account
        c = service_account.Credentials.from_service_account_info(info, scopes=[SCOPE])
        sess = AuthorizedSession(c)
        r = sess.post(f'https://playintegrity.googleapis.com/v1/{PKG}:decodeIntegrityToken',
                      json={'integrity_token': 'dummy-test-token'}, timeout=15)
    except Exception as e:
        notify('Integrity setup check FAIL', head + f'Google se rabta/credentials error: {e}', False)
        return
    body = (r.text or '')[:300].replace('\n', ' ')
    if r.status_code == 400:
        verdict = 'OK: credentials aur API kaam kar rahe hain (dummy token ka reject hona theek he).'
        ok = True
    elif r.status_code == 403:
        verdict = ('FAIL 403: API us project mein enable nahi, ya service account ko ijazat nahi, '
                   'ya Play Console mein app is Cloud project se link nahi.')
        ok = False
    elif r.status_code == 404:
        verdict = 'FAIL 404: package name Google ko nahi mila (PLAY_INTEGRITY_PACKAGE check karein).'
        ok = False
    else:
        verdict = f'HTTP {r.status_code}: dekhein.'
        ok = r.status_code == 200
    notify('Integrity setup check ' + ('OK' if ok else 'FAIL'), head + f'{verdict}\nGoogle: {body}', ok)


if __name__ == '__main__':
    try:
        main()
    except Exception as e:
        print('check script crash:', e)
    sys.exit(0)
