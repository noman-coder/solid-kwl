"""Small static check for the customer app (runs without Flutter / Dart). The workflow runs it before building.

Usage (from the customer_app/ folder):  python3 tool/check_app.py

What it checks:
  1. ( ) { } [ ] are balanced in every .dart file in lib/ (strings / comments / ${...} are taken into account).
  2. Every import resolves: relative file exists, package is in pubspec.yaml (except flutter / dart: sdk ones).
  3. The server URL is only in services/api.dart (nowhere in app screens - customers should not see it).
  4. No trace of secrets / private keys (license_private, google-services.json, key.properties, keystore).
  5. No print( (debugPrint is used).
  6. pubspec name / app id / required files (workflow, patch scripts, icons) exist.
On a problem it prints a clear line with the file and exits with code 1.
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LIB = os.path.join(ROOT, 'lib')
errors = []


def err(msg):
    errors.append(msg)


# ------------------------------------------------------------------ 1. brackets

PAIRS = {')': '(', '}': '{', ']': '['}


def check_brackets(path, src):
    """Bracket check for Dart source: handles strings, comments, raw strings and code inside '${ ... }'."""
    stack = []          # (char, line)
    i, n, line = 0, len(src), 1

    def fail(msg):
        err(f'{rel(path)}:{line}: {msg}')

    def skip_string(i, line):
        """src[i] is the opening quote of a string; return the position (and line) after the string.
        Code inside ${...} is bracket-checked too (recursive)."""
        raw = i > 0 and src[i - 1] == 'r' and (i < 2 or not (src[i - 2].isalnum() or src[i - 2] == '_'))
        q = src[i]
        triple = src[i:i + 3] == q * 3
        end = q * 3 if triple else q
        i += len(end)
        while i < n:
            c = src[i]
            if c == '\n':
                line += 1
                if not triple:
                    fail('string not closed on the same line')
                    return i + 1, line
            if not raw and c == '\\':
                i += 2
                continue
            if src.startswith(end, i):
                return i + len(end), line
            if not raw and c == '$' and src[i + 1:i + 2] == '{':
                depth, i = 1, i + 2
                while i < n and depth:
                    ch = src[i]
                    if ch == '\n':
                        line += 1
                    if ch in '\'"':
                        i, line = skip_string(i, line)
                        continue
                    if ch == '{':
                        depth += 1
                    elif ch == '}':
                        depth -= 1
                    i += 1
                continue
            i += 1
        fail('string not closed')
        return i, line

    while i < n:
        c = src[i]
        if c == '\n':
            line += 1
            i += 1
        elif src.startswith('//', i):
            while i < n and src[i] != '\n':
                i += 1
        elif src.startswith('/*', i):
            j = src.find('*/', i + 2)
            if j < 0:
                fail('/* comment not closed')
                return
            line += src.count('\n', i, j)
            i = j + 2
        elif c in '\'"':
            i, line = skip_string(i, line)
        elif c in '({[':
            stack.append((c, line))
            i += 1
        elif c in ')}]':
            if not stack:
                fail(f'extra "{c}"')
                return
            o, ol = stack.pop()
            if o != PAIRS[c]:
                fail(f'found "{c}" but "{o}" (line {ol}) was open')
                return
            i += 1
        else:
            i += 1
    for o, ol in stack:
        err(f'{rel(path)}:{ol}: "{o}" not closed')


def rel(p):
    return os.path.relpath(p, ROOT).replace(os.sep, '/')


# ------------------------------------------------------------------ pubspec

pub_path = os.path.join(ROOT, 'pubspec.yaml')
pub = open(pub_path, encoding='utf-8').read() if os.path.exists(pub_path) else ''
if not pub:
    err('pubspec.yaml not found')
if not re.search(r'^name:\s*kconn_customer\s*$', pub, re.M):
    err('pubspec.yaml: name must be kconn_customer (matches the workflow --project-name)')
deps = set()
m = re.search(r'^dependencies:\s*\n((?:[ \t]+.*\n|\n)+)', pub, re.M)
if m:
    for ln in m.group(1).splitlines():
        mm = re.match(r'^  ([a-z_0-9]+):', ln)
        if mm:
            deps.add(mm.group(1))

# ------------------------------------------------------------------ dart files

dart_files = []
for base, _d, files in os.walk(LIB):
    for f in files:
        if f.endswith('.dart'):
            dart_files.append(os.path.join(base, f))
dart_files.sort()
if not dart_files:
    err('no .dart files in lib/')

IMPORT_RE = re.compile(r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]''', re.M)
for path in dart_files:
    src = open(path, encoding='utf-8').read()
    check_brackets(path, src)
    for imp in IMPORT_RE.findall(src):
        if imp.startswith('dart:'):
            continue
        if imp.startswith('package:'):
            pkg = imp[len('package:'):].split('/')[0]
            if pkg not in deps and pkg not in ('flutter', 'kconn_customer'):
                err(f'{rel(path)}: package "{pkg}" is not in pubspec.yaml dependencies')
            if pkg == 'kconn_customer':
                target = os.path.join(LIB, imp.split('/', 1)[1])
                if not os.path.exists(target):
                    err(f'{rel(path)}: import not found: {imp}')
            continue
        target = os.path.normpath(os.path.join(os.path.dirname(path), imp))
        if not os.path.exists(target):
            err(f'{rel(path)}: imported file not found: {imp}')
    if re.search(r'(?<![A-Za-z_.])print\(', src):
        err(f'{rel(path)}: do not use print(, use debugPrint')
    if rel(path) != 'lib/services/api.dart' and re.search(r'khanewal|https?://', src, re.I):
        for ln_no, ln in enumerate(src.splitlines(), 1):
            # The OpenStreetMap tile URL and flutter_map's userAgentPackageName (app id) are not the server address - allowed
            if 'tile.openstreetmap.org' in ln or 'userAgentPackageName' in ln:
                continue
            if re.search(r'khanewal|https?://', ln, re.I) and not ln.lstrip().startswith('//') \
                    and not ln.lstrip().startswith('///'):
                err(f'{rel(path)}:{ln_no}: server URL / name must only be in services/api.dart (customers should not see it)')
    if re.search(r'license_private|google-services\.json|key\.properties|\.jks|\.keystore', src):
        err(f'{rel(path)}: secrets / keys must not be mentioned in app code')

# ------------------------------------------------------------------ required files

for need in ('pubspec.yaml', 'assets/icon/app_icon.png', 'assets/icon/app_icon_fg.png', 'lib/main.dart',
             'lib/theme.dart', 'lib/services/api.dart', 'lib/services/app_state.dart',
             'lib/screens/login.dart', 'lib/screens/register.dart', 'lib/screens/otp.dart',
             'lib/screens/forgot.dart', 'lib/screens/shell.dart', 'lib/screens/home_tab.dart',
             'lib/screens/area_picker.dart', 'lib/models/home.dart',
             'lib/screens/stores_tab.dart', 'lib/screens/store_detail.dart', 'lib/models/stores.dart',
             'lib/widgets/store_card.dart', 'lib/widgets/store_product_tile.dart',
             'lib/services/push.dart', 'lib/widgets/in_app_banner.dart',
             'lib/screens/notification_permission.dart', 'lib/screens/permissions_help.dart',
             'tool/patch_gradle.py', 'tool/patch_manifest.py', 'tool/patch_push.py',
             'tool/patch_notification.py', 'tool/patch_signing.py'):
    if not os.path.exists(os.path.join(ROOT, need)):
        err(f'required file not found: {need}')

# every asset listed in pubspec must exist
for a in re.findall(r'^\s*-\s*(assets/[^\s#]+)', pub, re.M):
    if not os.path.exists(os.path.join(ROOT, a)):
        err(f'pubspec.yaml asset not found: {a}')

# workflow
wf = os.path.join(os.path.dirname(ROOT), '.github', 'workflows', 'build_customer_apk.yml')
if os.path.exists(wf):
    w = open(wf, encoding='utf-8').read()
    if "APP_ID: 'com.khanewal.customer.app'" not in w:
        err('build_customer_apk.yml: APP_ID com.khanewal.customer.app missing')
    if 'GOOGLE_SERVICES_JSON_CUSTOMER' not in w:
        err('build_customer_apk.yml: GOOGLE_SERVICES_JSON_CUSTOMER secret missing')
    if 'publish_release.sh" Customer-App customer_app' not in w:
        err('build_customer_apk.yml: private release upload step missing')
# (CI checks out the repo, so the workflow is always there; skip when only customer_app was copied)

# Phase C17: pubspec version and kAppVersion in utils.dart must match (Settings shows it)
mv = re.search(r'^version:\s*([0-9.]+)\+(\d+)\s*$', pub, re.M)
ut_path = os.path.join(ROOT, 'lib', 'utils.dart')
ut = open(ut_path, encoding='utf-8').read() if os.path.exists(ut_path) else ''
mk = re.search(r"kAppVersion\s*=\s*'([0-9.]+) \((\d+)\)'", ut)
if not mv:
    err('pubspec.yaml: expected version: X.Y.Z+N')
elif not mk:
    err("lib/utils.dart: kAppVersion = 'X.Y.Z (N)' not found")
elif (mv.group(1), mv.group(2)) != (mk.group(1), mk.group(2)):
    err(f'version mismatch: pubspec {mv.group(1)}+{mv.group(2)} and kAppVersion {mk.group(1)} ({mk.group(2)})')

# release workflow: same APP_ID / APP_NAME / API_BASE as the APK workflow, and secrets only from secrets
wf_dir = os.path.join(os.path.dirname(ROOT), '.github', 'workflows')
apk_p, rel_p = os.path.join(wf_dir, 'build_customer_apk.yml'), os.path.join(wf_dir, 'build_customer_release.yml')
if os.path.exists(apk_p) and os.path.exists(rel_p):
    a_txt, r_txt = open(apk_p, encoding='utf-8').read(), open(rel_p, encoding='utf-8').read()
    for key in ('APP_NAME', 'APP_ID', 'API_BASE'):
        ma, mr = re.search(rf'^\s*{key}:\s*(.+)$', a_txt, re.M), re.search(rf'^\s*{key}:\s*(.+)$', r_txt, re.M)
        if not ma or not mr or ma.group(1).strip() != mr.group(1).strip():
            err(f'{key} differs between the apk and release workflows')
    for sec in ('CUSTOMER_KEYSTORE_BASE64', 'CUSTOMER_KEYSTORE_PASSWORD', 'CUSTOMER_KEY_ALIAS', 'CUSTOMER_KEY_PASSWORD'):
        if f'secrets.{sec}' not in r_txt:
            err(f'build_customer_release.yml: secret {sec} missing')

# no secret files in the repo
for base, _d, files in os.walk(ROOT):
    for f in files:
        if f in ('license_private.key', 'key.properties', 'google-services.json') or f.endswith(('.jks', '.keystore')):
            err(f'secret file must not be in customer_app: {rel(os.path.join(base, f))}')

if errors:
    print('CHECK FAILED:')
    for e in errors:
        print(' -', e)
    sys.exit(1)
print(f'CHECK PASSED: {len(dart_files)} dart files, brackets / imports / server URL / secrets all OK.')
