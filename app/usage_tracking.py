"""Usage time tracking: kaun user app / web par roz kitni der on raha.

- Apps (customer / vendor / rider) aur web pages sirf jab screen par khule hon, har 30 second ping bhejte hain.
- Server do ping ke darmiyan ka asal waqt jodta hai (zyada se zyada MAX_GAP). Is liye 2 tab khule hon to
  waqt double nahi hota, aur ping ruk jaye (app band / phone lock) to waqt nahi jurta.
- Sirf naye table UserDailyUsage mein likhta hai. Har cheez try/except mein: tracking ki ghalti kabhi
  kisi page ya app ko nahi rokti.
"""
import logging

from django.db import IntegrityError, transaction
from django.utils import timezone

logger = logging.getLogger(__name__)

PING_SECONDS = 30      # apps / web is waqfe se ping bhejte hain
MIN_GAP = 10           # is se jaldi aaya ping (double tab / double call) ginti mein nahi
MAX_GAP = 75           # is se lamba waqfa = user chala gaya tha; agla ping naya session
DAY_CAP = 24 * 3600


def role_for(user):
    """Web user ka role (app endpoints apna role khud dete hain)."""
    try:
        if user.is_staff or user.is_superuser:
            return 'staff'
        if hasattr(user, 'shareholder_profile'):
            return 'shareholder'
        if hasattr(user, 'vendor_profile'):
            return 'vendor'
        if hasattr(user, 'rider_profile'):
            return 'rider'
        if hasattr(user, 'customer_profile'):
            return 'customer'
        return 'staff'          # ERP ka login (salesman, cashier ...) jis ka portal profile nahi
    except Exception:
        return 'other'


def _apply(user, platform, role, app_version, now, day):
    from .models import UserDailyUsage

    with transaction.atomic():
        obj, created = UserDailyUsage.objects.select_for_update().get_or_create(
            user=user, day=day, platform=platform,
            defaults={'role': role, 'seconds': 0, 'sessions': 1, 'pings': 1,
                      'first_seen': now, 'last_seen': now, 'app_version': app_version},
        )
        if created:
            return obj
        gap = (now - obj.last_seen).total_seconds()
        if gap < MIN_GAP:
            return obj
        fields = ['pings', 'last_seen', 'role']
        if gap <= MAX_GAP:
            obj.seconds = min(DAY_CAP, obj.seconds + int(round(gap)))
            fields.append('seconds')
        else:
            obj.sessions += 1
            fields.append('sessions')
        obj.pings += 1
        obj.last_seen = now
        obj.role = role
        if app_version and app_version != obj.app_version:
            obj.app_version = app_version
            fields.append('app_version')
        obj.save(update_fields=fields)
        return obj


def record_ping(user, platform, role, app_version=''):
    """Aik ping darj karo. Kabhi exception bahar nahi phenkta."""
    if user is None or not getattr(user, 'is_authenticated', False) or not user.is_active:
        return None
    platform = 'app' if platform == 'app' else 'web'
    app_version = str(app_version or '')[:20]
    now = timezone.now()
    day = timezone.localtime(now).date()
    for _ in range(2):          # do requests aik saath nayi row banayein to dusri dafa wali row mil jati hai
        try:
            return _apply(user, platform, role, app_version, now, day)
        except IntegrityError:
            continue
        except Exception:
            logger.exception("Usage ping failed")
            return None
    return None


def fmt_duration(seconds):
    """3725 -> '1h 2m', 45 -> '0m'."""
    seconds = int(seconds or 0)
    h, rem = divmod(seconds, 3600)
    m = rem // 60
    return f"{h}h {m}m" if h else f"{m}m"


# Web pages mein lagne wala chhota script (UsagePingMiddleware lagata hai). Tab screen par ho aur
# user ne pichhle 2 minute mein kuch kiya ho (mouse / touch / scroll / key) tabhi ping jata hai.
WEB_SNIPPET = (
    "<script>(function(){if(window.__kcUsage)return;window.__kcUsage=1;var a=Date.now();"
    "['mousemove','keydown','scroll','touchstart','click'].forEach(function(e){"
    "window.addEventListener(e,function(){a=Date.now();},{passive:true});});"
    "function p(){if(document.visibilityState!=='visible'||Date.now()-a>120000)return;"
    "try{fetch('/usage/ping/',{method:'POST',credentials:'same-origin',keepalive:true,"
    "headers:{'X-Requested-With':'XMLHttpRequest'}});}catch(e){}}"
    "setTimeout(p,3000);setInterval(p," + str(PING_SECONDS * 1000) + ");})();</script>"
)
