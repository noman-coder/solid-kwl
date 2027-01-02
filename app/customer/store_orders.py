"""
Step 2 - Multi-vendor cart and vendor orders.

This file has 2 parts:

A) CART RULES  (customer side)
   - the cart holds one store at a time (store = vendor, or vendor_id=0 for the shop's own items)
   - the store's delivery fee, minimum order and open/closed apply at checkout

B) VENDOR ORDER ACTIONS  (vendor side)
   - notify the vendor of a new order
   - Accept / Reject / Ready
   - on Reject: notify the customer with the reason + refund note + other store suggestions

Order status uses the existing SaleOrder statuses (admin work continues as before):
    pending   -> "New" for the vendor
    confirmed -> Accepted (being prepared)
    ready     -> Ready (for rider/customer)
    delivered -> Delivered (vendor marks it; cash received)
    cancelled -> Rejected (with reject_reason)
"""
import logging
from decimal import Decimal

from django.utils.timezone import now

from . import delivery_pin

logger = logging.getLogger(__name__)

ZERO = Decimal('0.00')

# The vendor picks one of these reasons when rejecting
REJECT_REASONS = [
    ('out_of_stock', 'Item is out of stock'),
    ('store_busy', 'Store is very busy right now'),
    ('store_closed', 'Store is closing'),
    ('out_of_area', 'No delivery in your area'),
    ('price_issue', 'Problem with item price/details'),
    ('other', 'Other reason'),
]
REJECT_REASON_LABELS = dict(REJECT_REASONS)

# vendor action -> (from statuses, new status)
ACTIONS = {
    'accept': (('pending',), 'confirmed'),
    'reject': (('pending',), 'cancelled'),
    'ready': (('confirmed', 'processing'), 'ready'),
    'delivered': (('ready',), 'delivered'),
}


# ============================================================
# A) CART RULES
# ============================================================

def _vendor_ids_in_cart(cart):
    """Which stores the cart items belong to. 0 = shop's own. Old session items (no vendor_id) are read from the DB."""
    ids = set()
    missing = []
    for item in (cart or {}).values():
        if 'vendor_id' in item:
            ids.add(int(item.get('vendor_id') or 0))
        elif item.get('product_id'):
            missing.append(item['product_id'])
    if missing:
        from ..models import Product
        for vid in Product.objects.filter(pk__in=missing).values_list('vendor_id', flat=True):
            ids.add(int(vid or 0))
    return ids


def cart_store_id(cart):
    """The cart's store id (0 = shop). None if the cart is empty."""
    ids = _vendor_ids_in_cart(cart)
    return sorted(ids)[0] if ids else None


def get_store_profile(vendor_id):
    """VendorProfile for vendor_id (or None: shop's own items / no profile)."""
    if not vendor_id:
        return None
    from ..models import VendorProfile
    return VendorProfile.objects.filter(vendor_id=vendor_id).first()


def store_name(vendor_id):
    """Store name shown to the customer."""
    prof = get_store_profile(vendor_id)
    if prof:
        return prof.business_name
    from ..models import CompanyInfo
    company = CompanyInfo.objects.first()
    return company.name if company else 'Shop'


def cart_store_rules(cart, subtotal):
    """
    Rules of the cart's store: delivery fee, minimum order, open/closed.

    Nothing applies to the shop's own items (vendor_id=0) - the old delivery system is used.
    """
    ids = _vendor_ids_in_cart(cart)
    vendor_id = sorted(ids)[0] if ids else 0
    prof = get_store_profile(vendor_id)
    subtotal = Decimal(str(subtotal or 0))
    rules = {
        'vendor_id': vendor_id,
        'is_vendor_store': prof is not None,
        'mixed': len(ids) > 1,
        'profile': prof,
        'name': prof.business_name if prof else store_name(0),
        'delivery_fee': ZERO,
        'min_order': ZERO,
        'min_ok': True,
        'short_by': ZERO,
        'is_open': True,
        'closed_message': '',
        'time_text': '',
    }
    if prof is None:
        return rules

    min_order = Decimal(prof.min_order_amount or 0)
    rules.update({
        'delivery_fee': Decimal(prof.delivery_fee or 0),
        'min_order': min_order,
        'min_ok': subtotal >= min_order,
        'short_by': max(min_order - subtotal, ZERO),
        'is_open': prof.is_open_now,
        'time_text': f"{prof.delivery_time_min}-{prof.delivery_time_max} min",
    })
    if not prof.is_open_now:
        rules['closed_message'] = f'{prof.business_name} is currently closed, please order later.'
    return rules


def vendor_delivery_info(rules):
    """Dict like calculate_delivery_charges, but with the store's own fee."""
    fee = rules['delivery_fee']
    return {
        'charges': fee,
        'type': 'standard',
        'time_estimate': rules['time_text'],
        'message': f"🚚 {rules['name']} delivery",
        'is_free': fee <= 0,
    }


def vendor_delivery_options(rules):
    info = vendor_delivery_info(rules)
    return [{
        'type': 'standard',
        'label': f"🚚 {rules['name']} Delivery",
        'charges': info['charges'],
        'time': info['time_estimate'],
        'is_free': info['is_free'],
        'is_default': True,
    }]


def validate_cart_for_order(cart, subtotal):
    """Check before ordering. Returns a message (str) if there is a problem, else None."""
    rules = cart_store_rules(cart, subtotal)
    if rules['mixed']:
        return 'Your cart has items from different stores. Clear the cart and order from one store.'
    if rules['is_vendor_store']:
        if not rules['is_open']:
            return rules['closed_message']
        if not rules['min_ok']:
            return (f"{rules['name']} has a minimum order of Rs. {rules['min_order']:,.0f}. "
                    f"Add Rs. {rules['short_by']:,.0f} more.")
    return None


def store_order_fields(cart, cart_data, payment_method):
    """Store fields for SaleOrder.objects.create(...)."""
    rules = cart_data.get('store') or cart_store_rules(cart, cart_data.get('subtotal', 0))
    prof = rules.get('profile')
    return {
        'vendor': prof.vendor if prof else None,
        'delivery_fee': cart_data.get('delivery_charges') or ZERO,
        'payment_method': payment_method or '',
    }


# ============================================================
# B) VENDOR ORDER ACTIONS
# ============================================================

def order_payable_total(order):
    """Items + delivery fee - discount."""
    return order.total_after_discount() + (order.delivery_fee or ZERO)


# ============================================================
# ORDER ALERT RECIPIENTS (admin / shop admin)
# ============================================================

def order_admin_users():
    """
    Who should hear about new orders / cancels / refunds: superusers + shop admin (staff) users.
    Vendor, customer, rider and shareholder accounts are excluded.
    Earlier only superusers were included, so shop admins got no bell/email.
    """
    from django.contrib.auth.models import User
    from django.db.models import Q
    users = User.objects.filter(is_active=True).filter(Q(is_superuser=True) | Q(is_staff=True))
    return [u for u in users.distinct()
            if u.is_superuser or not any(hasattr(u, rel) for rel in
                                         ('vendor_profile', 'customer_profile', 'rider_profile',
                                          'shareholder_profile'))]


def admin_alert_emails():
    """
    Email addresses for order alerts (no duplicates). Sources:
      1. email of superuser + staff users
      2. settings.ORDER_ALERT_EMAILS (.env: ORDER_ALERT_EMAILS=a@x.com,b@y.com)
      3. if none of the above, the Company email (so an alert is never lost)
    """
    from django.conf import settings
    seen, out = set(), []

    def add(addr):
        addr = (addr or '').strip()
        if addr and '@' in addr and addr.lower() not in seen:
            seen.add(addr.lower())
            out.append(addr)

    for u in order_admin_users():
        add(u.email)
    for addr in (getattr(settings, 'ORDER_ALERT_EMAILS', None) or []):
        add(addr)
    if not out:
        try:
            from ..models import CompanyInfo
            company = CompanyInfo.objects.first()
            add(getattr(company, 'email', ''))
        except Exception:
            pass
    return out


def notify_admins(title, message, link=None, kind='info', email=True):
    """In-app (bell) notification to all admin / shop admin users."""
    for admin in order_admin_users():
        _notify(admin, title, message, link, kind, email=email)


def notify_vendor_user(order, title, message, link='/shop/vendor/orders/', kind='info'):
    """Bell notification to the order's store (vendor)."""
    if not order.vendor_id:
        return
    prof = get_store_profile(order.vendor_id)
    if prof:
        _notify(prof.user, title, message, link, kind)


def _notify(user, title, message, link=None, kind='info', email=True):
    if not user:
        return
    try:
        from ..models import Notification
        Notification.send(user=user, title=title, message=message,
                          notification_type=kind, category='sales', link=link, send_email=email)
    except Exception as exc:  # a notification must never block the order
        logger.error("Notification error: %s", exc)


def _customer_user(order):
    portal = getattr(order.customer, 'portal_profile', None)
    return getattr(portal, 'user', None)


def notify_vendor_new_order(order):
    """In-app notification to the vendor on a new order (vendor dashboard/navbar)."""
    if not order.vendor_id:
        return
    prof = get_store_profile(order.vendor_id)
    if not prof:
        return
    try:
        # Phone push (even when the app is closed). A failure must never block the order.
        from .. import vendor_push
        vendor_push.notify_new_order(order.pk)
    except Exception:
        logger.exception('Vendor push (new order) hook failed')
    items = order.items.count()
    _notify(
        prof.user,
        f'🛒 Naya order #{order.order_no}',
        (f'{order.customer.name} - {items} item(s)\n'
         f'Total: Rs. {order_payable_total(order):,.0f}\n'
         f'Dashboard mein Accept ya Reject karein.'),
        link='/shop/vendor/orders/',
        kind='sale',
        email=False,   # the vendor gets a dedicated email from email_new_order
    )


def _order_items(order):
    items = []
    for it in order.items.select_related('product'):
        price = it.price or ZERO
        items.append({'name': getattr(it.product, 'name', '?'), 'qty': it.qty,
                      'price': float(price), 'total': float(price * Decimal(str(it.qty or 0)))})
    return items


def vendor_email_for(vendor_id):
    """Vendor email: the portal user's, else the Vendor record's (if any)."""
    prof = get_store_profile(vendor_id)
    if not prof:
        return ''
    return ((prof.user.email if prof.user_id else '') or getattr(prof.vendor, 'email', '') or '').strip()


def email_new_order(order, request=None):
    """
    EMAIL on a new order: to the vendor (if it is a store order) and the admin(s) (superusers).
    The order is never blocked: errors are logged. Sends after the transaction commits.
    """
    from django.db import transaction

    def _send():
        try:
            from django.contrib.auth.models import User
            from ..utils.email_helper import send_admin_order_notification, send_vendor_order_notification

            customer = order.customer
            items = _order_items(order)
            total = float(order_payable_total(order))
            method = order.payment_method or 'cod'
            phone = getattr(customer, 'contact_number', '') or 'N/A'
            address = getattr(customer, 'address', '') or ''

            def link(path):
                return request.build_absolute_uri(path) if request else None

            # --- vendor ---
            if order.vendor_id:
                to = vendor_email_for(order.vendor_id)
                if to:
                    send_vendor_order_notification(
                        vendor_email=to, order_no=order.order_no, store_name=store_name(order.vendor_id),
                        customer_name=customer.name, customer_phone=phone, address=address, items=items,
                        total_amount=total, payment_method=method, order_link=link('/shop/vendor/orders/'))
                else:
                    logger.warning('Order %s: vendor %s ki email nahi, vendor ko mail nahi gayi.',
                                   order.order_no, order.vendor_id)

            # --- admin(s) ---
            admin_emails = admin_alert_emails()
            if admin_emails:
                send_admin_order_notification(
                    admin_emails=admin_emails, order_no=order.order_no, customer_name=customer.name,
                    customer_phone=phone, total_amount=total, items_count=len(items), payment_method=method,
                    order_link=link(f'/orders/sale/{order.id}/'),
                    store_name=store_name(order.vendor_id) if order.vendor_id else None,
                    items=items, address=address)
            else:
                logger.warning('Order %s: admin ki koi email nahi (user email / ORDER_ALERT_EMAILS / company email), admin ko mail nahi gayi.', order.order_no)
        except Exception:
            logger.exception('New order email failed (order %s)', getattr(order, 'order_no', '?'))

    transaction.on_commit(_send)


def whatsapp_link(phone, text):
    """wa.me link (not sent automatically - the vendor clicks to send)."""
    try:
        from ..whatsapp_utils import WhatsAppSender
        res = WhatsAppSender.send_direct_message(phone, text)
        return res.get('url') if res.get('success') else None
    except Exception:
        return None


def customer_whatsapp_text(order, action):
    shop = store_name(order.vendor_id)
    if action == 'accept':
        eta = f" It will be ready in about {order.prep_minutes} min." if order.prep_minutes else ''
        return f"✅ {shop}: Your order #{order.order_no} has been accepted.{eta}"
    if action == 'ready':
        return f"📦 {shop}: Your order #{order.order_no} is ready."
    if action == 'delivered':
        return f"🎉 {shop}: Your order #{order.order_no} has been delivered. Thank you!"
    if action == 'reject':
        return (f"❌ {shop}: Sorry, order #{order.order_no} could not be accepted. "
                f"Reason: {order.reject_reason}")
    return ''


def suggest_other_stores(order, limit=3):
    """
    Other stores to suggest after a rejection: selling the same category and open now.
    Same-category stores first, then any open store.
    """
    from ..models import Product, VendorProfile

    live = Product.objects.filter(is_active=True, approval_status='approved', vendor__isnull=False)
    base = VendorProfile.objects.filter(
        is_approved=True, vendor__in=live.values('vendor')
    ).exclude(vendor_id=order.vendor_id).select_related('vendor')

    cat_ids = list(
        Product.objects.filter(saleorderitem__order=order)
        .exclude(category__isnull=True).values_list('category_id', flat=True).distinct()
    )
    picked, seen = [], set()
    if cat_ids:
        same = base.filter(vendor__in=live.filter(category_id__in=cat_ids).values('vendor'))
        for prof in same:
            if prof.is_open_now and prof.pk not in seen:
                picked.append(prof)
                seen.add(prof.pk)
    if len(picked) < limit:
        for prof in base:
            if prof.is_open_now and prof.pk not in seen:
                picked.append(prof)
                seen.add(prof.pk)
    return picked[:limit]


def refund_note(order):
    """Money message on rejection. With COD nothing was charged."""
    if (order.payment_method or 'cod') == 'cod':
        return 'It was Cash on Delivery, so you have not been charged.'
    return ('Your online payment will be fully refunded. '
            'Contact us if there is a problem with the refund.')


class OrderActionError(Exception):
    """Problem with a vendor action (wrong status, no reason, ...). The message is user-friendly."""


def clean_reject_reason(code, note):
    """Chosen reason + optional note -> text shown to the customer (max 200 chars)."""
    code = (code or '').strip()
    label = REJECT_REASON_LABELS.get(code)
    note = (note or '').strip()
    if not label:
        raise OrderActionError('Reject karne ki wajah chunein.')
    if code == 'other':
        if not note:
            raise OrderActionError('"Other reason" chunne par wajah likhna zaroori hai.')
        return note[:200]
    return (f'{label}. {note}' if note else label)[:200]


class DeliveryPinError(OrderActionError):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


RIDER_ACTIVE = ('assigned', 'picked_up', 'in_transit')


def active_rider_delivery(order):
    """Order par lagi hui rider ki chalti delivery, warna None."""
    from ..models import DeliveryInfo
    return (DeliveryInfo.objects.select_related('rider')
            .filter(sale_order=order, rider__isnull=False, status__in=RIDER_ACTIVE).first())


def close_stale_delivery(order, di):
    """Order pehle hi Delivered ho chuka magar rider ki list mein phansa hai: list se hata do.
    Kamai / cash khud nahi likhte (pata nahi saman kis ne pohanchaya). Wapas: rider ko message, warna ''."""
    if order.status not in ('delivered', 'invoiced') or di.status not in RIDER_ACTIVE:
        return ''
    di.status = 'cancelled'
    di.delivery_notes = 'Order rider ke baghair Delivered mark hua; kamai / cash admin check kare.'
    di.save()
    return (f'Order #{order.order_no} pehle hi Delivered mark ho chuka hai, aap ki list se hata diya. '
            'Kamai ya cash ke liye admin se baat karein.')


def apply_vendor_action(order, action, *, user, prep_minutes=None, reason_code='', reason_note='',
                        pin=None, skip_pin=False):
    """
    Apply the vendor's action. order must be inside select_for_update (transaction.atomic).
    Raises OrderActionError on failure.
    """
    if action not in ACTIONS:
        raise OrderActionError('Ghalat action.')
    allowed_from, new_status = ACTIONS[action]
    if order.status not in allowed_from:
        raise OrderActionError(
            f'Order #{order.order_no} ab "{order.get_status_display()}" hai, ye action nahi ho sakta.')

    if action == 'delivered' and not skip_pin:        # skip_pin sirf admin ke liye
        # rider laga ho to vendor deliver nahi kar sakta (rider apni delivery pehle hi 'delivered' kar deta hai)
        held = active_rider_delivery(order)
        if held:
            raise OrderActionError(f'Is order par rider {held.rider.name} hai. Ab rider hi deliver karega.')
        problem = delivery_pin.verify(order, pin)
        if problem:
            raise DeliveryPinError(*problem)

    if action == 'reject':
        order.reject_reason = clean_reject_reason(reason_code, reason_note)
    if action == 'accept' and prep_minutes:
        order.prep_minutes = prep_minutes

    order.status = new_status
    order.vendor_responded_at = now()
    order.save()
    if action == 'delivered':
        auto_invoice_delivered(order, user)
    after_vendor_action(order, action, user)


def auto_invoice_delivered(order, user):
    """
    Create the invoice (Sale) automatically on delivery, fully PAID (COD cash received / paid online).
    This fills vendor dashboard sales/commission, reduces stock and creates accounts.
    If anything fails (low stock, locked month...) delivery is not blocked: the order stays Delivered
    and the admin is notified to create the invoice manually.
    """
    from django.db import transaction
    from ..models import Sale, SaleItem

    if order.converted_to_sale_id:
        return None
    try:
        with transaction.atomic():
            from . import parchi
            parchi.stock_for_invoice(order)
            sale = Sale.objects.create(
                warehouse=order.warehouse,
                customer=order.customer,
                bill_no=f"INV-{order.order_no}",
                sale_date=now(),
                paid=Decimal('0.00'),
                discount_value=order.discount_value,
                created_by=user,
            )
            for item in order.items.all():
                SaleItem.objects.create(sale=sale, product=item.product, qty=item.qty, price=item.price)
            # Fully paid: the customer has paid for the items (COD cash / online)
            sale.paid = sale.total_amount()
            sale.save()
            order.status = 'invoiced'
            order.converted_to_sale = sale
            order.save()
        return sale
    except Exception as exc:
        logger.error("Auto invoice failed for order %s: %s", order.order_no, exc)
        try:
            from django.contrib.auth.models import User
            for admin in order_admin_users():
                _notify(admin, f'⚠️ Order #{order.order_no} ka invoice khud nahi bana',
                        f'Wajah: {exc}\nOrder Delivered hai, manually "Convert to Invoice" karein.',
                        f'/orders/sale/{order.id}/', 'warning')
        except Exception:
            pass
        return None


def after_vendor_action(order, action, user):
    """Tell the customer (and the admin on rejection)."""
    link = f'/shop/order/{order.id}/'
    cust_user = _customer_user(order)
    shop = store_name(order.vendor_id)

    if action == 'accept':
        eta = f'\nReady in about {order.prep_minutes} min.' if order.prep_minutes else ''
        _notify(cust_user, f'✅ Order #{order.order_no} accepted',
                f'{shop} accepted your order.{eta}{delivery_pin.notify_line(order)}', link, 'success')
    elif action == 'ready':
        _notify(cust_user, f'📦 Order #{order.order_no} is ready',
                f'Your items from {shop} are ready.{delivery_pin.notify_line(order)}', link, 'info')
    elif action == 'delivered':
        _notify(cust_user, f'🎉 Order #{order.order_no} delivered',
                f'Your order from {shop} has arrived. Thank you!', link, 'success')
        try:
            from django.contrib.auth.models import User
            for admin in order_admin_users():
                _notify(admin, f'✅ Order #{order.order_no} deliver ho gaya',
                        f'{shop} ne order deliver mark kiya. Rs. {order_payable_total(order):,.0f} '
                        f'({(order.payment_method or "cod").upper()}). '
                        + ('Invoice khud ban gaya.' if order.converted_to_sale_id else 'Ab invoice bana sakte hain.'),
                        f'/orders/sale/{order.id}/', 'success')
        except Exception as exc:
            logger.error("Delivered notify error: %s", exc)
    elif action == 'reject':
        _notify(cust_user, f'❌ Order #{order.order_no} rejected',
                f'{shop} did not accept the order.\nReason: {order.reject_reason}\n{refund_note(order)}',
                link, 'warning')
        # For online payments, remind the admin to refund
        if (order.payment_method or 'cod') != 'cod':
            try:
                from django.contrib.auth.models import User
                for admin in order_admin_users():
                    _notify(admin, f'💰 Refund karna hai - #{order.order_no}',
                            f'{shop} ne order reject kiya ({order.reject_reason}).\n'
                            f'Payment: {order.payment_method}, Rs. {order_payable_total(order):,.0f}',
                            f'/orders/sale/{order.id}/', 'warning')
            except Exception as exc:
                logger.error("Refund notify error: %s", exc)
