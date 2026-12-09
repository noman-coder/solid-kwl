"""flutter create ke baad Play Integrity ka Android hissa lagata hai.

Usage: python3 tool/patch_integrity.py android

1. app/build.gradle(.kts) mein  com.google.android.play:integrity  dependency
2. IntegrityChannel.kt  (MethodChannel 'kconn/integrity' -> Google se token)
3. MainActivity.kt mein channel register

Dobara chalane par kuch dobara nahi lagta. Format na mile to build saaf error ke saath ruk jati hai.
"""
import glob
import os
import re
import sys

android = sys.argv[1]
INTEGRITY_VER = '1.4.0'

# 1) gradle dependency
gradle = None
for n in ('build.gradle.kts', 'build.gradle'):
    p = os.path.join(android, 'app', n)
    if os.path.exists(p):
        gradle = p
        break
if not gradle:
    sys.exit('android/app/build.gradle(.kts) nahi mila')
g = open(gradle, encoding='utf-8').read()
if 'com.google.android.play:integrity' not in g:
    dep = (f'implementation("com.google.android.play:integrity:{INTEGRITY_VER}")' if gradle.endswith('.kts')
           else f"implementation 'com.google.android.play:integrity:{INTEGRITY_VER}'")
    g += f'\ndependencies {{\n    {dep}\n}}\n'
    open(gradle, 'w', encoding='utf-8').write(g)

# 2) + 3) Kotlin files
cands = glob.glob(os.path.join(android, 'app', 'src', 'main', '**', 'MainActivity.kt'), recursive=True)
if not cands:
    sys.exit('MainActivity.kt nahi mila')
main = cands[0]
src = open(main, encoding='utf-8').read()
m = re.search(r'^package\s+([\w.]+)', src, re.M)
if not m:
    sys.exit('MainActivity.kt mein package nahi mila')
pkg = m.group(1)
folder = os.path.dirname(main)

channel = f'''package {pkg}

import android.content.Context
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import com.google.android.play.core.integrity.IntegrityManagerFactory
import com.google.android.play.core.integrity.IntegrityTokenRequest

object IntegrityChannel {{
    fun register(ctx: Context, engine: FlutterEngine) {{
        MethodChannel(engine.dartExecutor.binaryMessenger, "kconn/integrity").setMethodCallHandler {{ call, result ->
            if (call.method != "token") {{
                result.notImplemented()
                return@setMethodCallHandler
            }}
            val nonce = call.argument<String>("nonce")
            val project = call.argument<Number>("project")?.toLong() ?: 0L
            if (nonce.isNullOrEmpty()) {{
                result.error("integrity", "nonce missing", null)
                return@setMethodCallHandler
            }}
            try {{
                val builder = IntegrityTokenRequest.builder().setNonce(nonce)
                if (project > 0L) builder.setCloudProjectNumber(project)
                IntegrityManagerFactory.create(ctx.applicationContext)
                    .requestIntegrityToken(builder.build())
                    .addOnSuccessListener {{ result.success(it.token()) }}
                    .addOnFailureListener {{ result.error("integrity", it.message, null) }}
            }} catch (e: Exception) {{
                result.error("integrity", e.message, null)
            }}
        }}
    }}
}}
'''
open(os.path.join(folder, 'IntegrityChannel.kt'), 'w', encoding='utf-8').write(channel)

if 'IntegrityChannel.register' not in src:
    activity = f'''package {pkg}

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {{
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {{
        super.configureFlutterEngine(flutterEngine)
        IntegrityChannel.register(this, flutterEngine)
    }}
}}
'''
    open(main, 'w', encoding='utf-8').write(activity)
print('Play Integrity patch laga diya:', pkg)
