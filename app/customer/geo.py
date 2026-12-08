"""
Location helpers (store verification + nearby stores for customers).

- parse_coords      : validates and extracts lat/lng/accuracy from POST/JSON
- haversine_km      : distance between two points (km)
- format_distance   : 850 m / 2.3 km
- get_customer_location / save_customer_location : session (+ logged-in customer's profile)

Privacy: customer coordinates are never shown to vendors or other customers.
Store coordinates are not printed on pages either; the customer only sees a distance like "2.3 km".
"""
import json
import math

from django.conf import settings
from django.utils import timezone

CUSTOMER_LOC_KEY = 'customer_location'     # session: {'lat':..,'lng':..,'ts': iso}


def parse_coords(request):
    """Returns (lat, lng, accuracy_m_or_None, error_text_or_None). Works with a JSON body or form POST."""
    data = {}
    if request.content_type and 'json' in request.content_type:
        try:
            data = json.loads(request.body or b'{}')
        except (ValueError, TypeError):
            return None, None, None, 'Invalid location data'
    else:
        data = request.POST
    try:
        lat = float(data.get('lat'))
        lng = float(data.get('lng'))
    except (TypeError, ValueError):
        return None, None, None, 'Invalid location data'
    if not (math.isfinite(lat) and math.isfinite(lng)) or not (-90 <= lat <= 90) or not (-180 <= lng <= 180):
        return None, None, None, 'Invalid location data'
    if lat == 0 and lng == 0:
        return None, None, None, 'Invalid location data'
    acc = data.get('accuracy')
    try:
        acc = float(acc) if acc not in (None, '') else None
        if acc is not None and (not math.isfinite(acc) or acc < 0):
            acc = None
    except (TypeError, ValueError):
        acc = None
    return round(lat, 6), round(lng, 6), (round(acc, 1) if acc is not None else None), None


def max_accuracy_m():
    """Largest acceptable GPS error (meters) for vendor verification. Change via settings.VENDOR_LOCATION_MAX_ACCURACY_M."""
    return float(getattr(settings, 'VENDOR_LOCATION_MAX_ACCURACY_M', 500))


def haversine_km(lat1, lng1, lat2, lng2):
    r = 6371.0088
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp, dl = p2 - p1, math.radians(lng2 - lng1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.asin(min(1.0, math.sqrt(a)))


def format_distance(km):
    if km is None:
        return ''
    if km < 1:
        return f"{int(round(km * 1000, -1)) or 10} m"
    return f"{km:.1f} km"


def get_customer_location(request):
    """(lat, lng) or None. Session first, then the logged-in customer's saved profile."""
    loc = request.session.get(CUSTOMER_LOC_KEY)
    if isinstance(loc, dict) and loc.get('lat') is not None and loc.get('lng') is not None:
        return float(loc['lat']), float(loc['lng'])
    try:
        if request.user.is_authenticated and hasattr(request.user, 'customer_profile'):
            cp = request.user.customer_profile
            if cp.latitude is not None and cp.longitude is not None:
                return float(cp.latitude), float(cp.longitude)
    except Exception:
        pass
    return None


def save_customer_location(request, lat, lng):
    request.session[CUSTOMER_LOC_KEY] = {'lat': lat, 'lng': lng, 'ts': timezone.now().isoformat()}
    request.session.modified = True
    try:
        if request.user.is_authenticated and hasattr(request.user, 'customer_profile'):
            cp = request.user.customer_profile
            cp.latitude, cp.longitude, cp.location_updated_at = lat, lng, timezone.now()
            cp.save(update_fields=['latitude', 'longitude', 'location_updated_at'])
    except Exception:
        pass     # if saving the profile fails, the session location still works


def attach_distances(stores, customer_loc):
    """Sets .distance_km and .distance_text on each store (only stores with a verified location)."""
    for st in stores:
        st.distance_km = None
        st.distance_text = ''
        if customer_loc and st.has_location:
            st.distance_km = haversine_km(customer_loc[0], customer_loc[1], st.latitude, st.longitude)
            st.distance_text = format_distance(st.distance_km)
    return stores
