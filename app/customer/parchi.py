"""
Parchi order: customer apni list ki photo store ko bhejta hai -> store items aur qeemat likhta hai ->
customer Confirm kare to aam SaleOrder banta hai (rider, delivery PIN, invoice sab pehle jaisa).

On / off sirf main admin, admin app se (shuru mein off). Off karne par nayi parchi band hoti hai;
jo parchi pehle se chal rahi hai woh mukammal ho sakti hai.
"""
from contextlib import contextmanager
from contextvars import ContextVar
from datetime import timedelta
from decimal import Decimal, InvalidOperation

from django.core.exceptions import PermissionDenied
from django.db import transaction
from django.db.models.signals import pre_delete, pre_save
from django.dispatch import receiver
from django.utils.timezone import now

from .. import admin_access, admin_guard
from ..models import (ParchiOrder, Product, SaleOrder, SaleOrderItem, SystemSetting, Warehouse)
from . import store_orders

SETTING_KEY = 'parchi_order_enabled'
MAX_OPEN = 3                       # ek customer ki ek waqt mein chalti parchiyan
MAX_ITEMS = 60
MAX_AMOUNT = Decimal('500000')
MAX_IMAGE_BYTES = 5 * 1024 * 1024
QUOTE_HOURS = 24                   # itni der baad qeemat purani ho jati hai
OPEN = ('sent', 'quoted')
SKU_PREFIX = 'PARCHI-'


class ParchiError(Exception):
    def __init__(self, message, code='parchi', status=409):
        super().__init__(message)
        self.code, self.status = code, status


# ---------- on / off ----------
def is_enabled():
    return SystemSetting.objects.filter(setting_key=SETTING_KEY, setting_value='true').exists()


_allowed = ContextVar('parchi_setting_write', default=False)


@contextmanager
def _writing():
    mark = _allowed.set(True)
    try:
        yield
    finally:
        _allowed.reset(mark)


@receiver(pre_save, sender=SystemSetting, dispatch_uid='parchi_setting_save')
@receiver(pre_delete, sender=SystemSetting, dispatch_uid='parchi_setting_delete')
def _only_main_admin(sender, instance, **kwargs):
    request = admin_guard._request.get()
    if request is None or _allowed.get():
        return
    keys = {instance.setting_key}
    if instance.pk:
        keys.update(SystemSetting.objects.filter(pk=instance.pk).values_list('setting_key', flat=True))
    if SETTING_KEY in keys and not admin_access.is_main(getattr(request, 'user', None)):
        raise PermissionDenied('Parchi order sirf main admin badal sakta hai.')


def set_enabled(on, user=None):
    """Sirf woh view bulaye jo main admin check kar chuka ho."""
    with _writing():
        SystemSetting.objects.update_or_create(setting_key=SETTING_KEY, defaults={
            'setting_value': 'true' if on else 'false',
            'description': 'Parchi order (customer list ki photo bheje)',
            'updated_by': user,
        })


# ---------- helpers ----------
def _store(vendor_id):
    prof = store_orders.get_store_profile(vendor_id)
    if prof is None or not prof.is_approved:
        raise ParchiError('Store nahi mila.', 'no_store', 404)
    return prof


def _require_open(prof):
    if not prof.is_open_now:
        raise ParchiError(f'{prof.business_name} is currently closed, please order later.', 'closed')


def _lock(pk, **owner):
    row = ParchiOrder.objects.select_for_update().filter(pk=pk, **owner).first()
    if row is None:
        raise ParchiError('Parchi nahi mili.', 'not_found', 404)
    return row


def _push_customer(parchi, title, body):
    try:
        from .. import customer_push
        customer_id = parchi.customer_id
        transaction.on_commit(lambda: customer_push.notify_customer(
            customer_id, title, body, data={'type': 'parchi', 'parchi_id': parchi.pk}, tag=f'parchi-{parchi.pk}'))
    except Exception:
        store_orders.logger.exception('parchi customer push failed')


def _push_vendor(parchi, title, body):
    try:
        from .. import vendor_push
        vendor_id, pk = parchi.vendor_id, parchi.pk
        transaction.on_commit(lambda: vendor_push.notify_vendor(
            vendor_id, title, body, data={'type': 'parchi', 'parchi_id': pk},
            channel=vendor_push.NEW_ORDERS_CHANNEL, tag=f'parchi-{pk}'))
    except Exception:
        store_orders.logger.exception('parchi vendor push failed')


# ---------- customer ----------
def send(customer, vendor_id, image, note, address):
    if not is_enabled():
        raise ParchiError('Parchi order abhi band hai.', 'disabled', 403)
    prof = _store(vendor_id)
    _require_open(prof)
    if ParchiOrder.objects.filter(customer=customer, status__in=OPEN).count() >= MAX_OPEN:
        raise ParchiError(f'Aap ki {MAX_OPEN} parchiyan pehle se chal rahi hain.', 'too_many')
    parchi = ParchiOrder.objects.create(customer=customer, vendor=prof.vendor, image=image,
                                        note=note[:500], address=address[:500])
    _push_vendor(parchi, '📝 Nayi parchi aayi', f'{customer.name} ne list bheji hai. Qeemat likhein.')
    return parchi


def cancel(customer, pk):
    with transaction.atomic():
        parchi = _lock(pk, customer=customer)
        if parchi.status not in OPEN:
            raise ParchiError('Ye parchi ab cancel nahi ho sakti.', 'bad_status')
        parchi.status = 'cancelled'
        parchi.save(update_fields=['status'])
    return parchi


def _placeholder_product(vendor):
    """SaleOrderItem ko product chahiye: har store ka ek chhupa hua product (shop par nazar nahi aata)."""
    product, _ = Product.objects.get_or_create(serial_no=f'{SKU_PREFIX}{vendor.pk}', defaults={
        'name': 'Parchi ka saman', 'vendor': vendor, 'is_active': False,
        'approval_status': 'approved', 'low_stock_threshold': 0})
    return product


def accept(profile, pk, request_ip=None):
    """Customer ne qeemat manzoor ki -> order banao aur store ki taraf se 'accepted' kar do."""
    customer = profile.customer
    with transaction.atomic():
        parchi = _lock(pk, customer=customer)
        if parchi.status == 'accepted' and parchi.order_id:      # double tap
            return parchi
        if parchi.status != 'quoted':
            raise ParchiError('Is parchi par abhi qeemat nahi aayi.', 'bad_status')
        if parchi.quoted_at < now() - timedelta(hours=QUOTE_HOURS):
            raise ParchiError('Qeemat purani ho gayi hai, nayi parchi bhejein.', 'expired')
        prof = _store(parchi.vendor_id)
        _require_open(prof)
        warehouse = Warehouse.objects.first()
        if warehouse is None:
            raise ParchiError('Orders cannot be placed right now. Please try again shortly.', 'no_warehouse', 503)
        product = _placeholder_product(prof.vendor)
        lines = '\n'.join(f"- {i['name']}" + (f" ({i['qty']})" if i['qty'] else '') + f": Rs. {i['price']}"
                          for i in parchi.items)
        order = SaleOrder.objects.create(
            vendor=prof.vendor, customer=customer, warehouse=warehouse, order_date=now(), status='pending',
            delivery_fee=parchi.delivery_fee, advance_payment=parchi.delivery_fee, payment_method='cod',
            created_by=profile.user, client_ip=request_ip or None,
            notes=(f'📝 PARCHI ORDER #{parchi.pk}\nPayment: cod\nDelivery Charge: Rs. {parchi.delivery_fee}\n'
                   f'Address: {parchi.address}\n{lines}'))
        SaleOrderItem.objects.create(order=order, product=product, qty=1, price=parchi.items_total)
        parchi.order = order
        parchi.status = 'accepted'
        parchi.save(update_fields=['order', 'status'])
        store_orders.apply_vendor_action(order, 'accept', user=prof.user)
        _push_vendor(parchi, f'✅ Order #{order.order_no} confirm',
                     'Customer ne parchi ki qeemat manzoor kar li. Saman tayyar karein.')
        store_orders.email_new_order(order)
    return parchi


def stock_for_invoice(order):
    """Invoice banne se theek pehle (usi transaction mein) placeholder ka 1 stock daalta hai.
    Cost = store ka hissa (commission kaat kar), jaisa store ke baqi products par hota hai."""
    from ..vendor_commission import commission_percent, vendor_share
    from .views_vendor_portal import _add_stock
    for item in order.items.select_related('product'):
        if (item.product.serial_no or '').startswith(SKU_PREFIX):
            prof = store_orders.get_store_profile(order.vendor_id)
            cost = vendor_share(item.price, 0, commission_percent(prof)) if prof else item.price
            _add_stock(item.product, order.warehouse, item.qty, cost, item.price)


# ---------- store ----------
def _money(value):
    try:
        amount = Decimal(str(value).strip()).quantize(Decimal('0.01'))
    except (InvalidOperation, ValueError):
        raise ParchiError('Har item ki qeemat number mein likhein.', 'bad_items', 400)
    if not amount.is_finite() or amount <= 0 or amount > MAX_AMOUNT:
        raise ParchiError('Qeemat sahi likhein.', 'bad_items', 400)
    return amount


def clean_items(raw):
    if not isinstance(raw, list) or not 1 <= len(raw) <= MAX_ITEMS:
        raise ParchiError(f'1 se {MAX_ITEMS} tak items likhein.', 'bad_items', 400)
    items, total = [], Decimal('0.00')
    for row in raw:
        name = str(row.get('name') or '').strip()[:80] if isinstance(row, dict) else ''
        if not name:
            raise ParchiError('Har item ka naam likhein.', 'bad_items', 400)
        price = _money(row.get('price'))
        total += price
        items.append({'name': name, 'qty': str(row.get('qty') or '').strip()[:30], 'price': str(price)})
    if total > MAX_AMOUNT:
        raise ParchiError('Total bohat zyada hai.', 'bad_items', 400)
    return items, total


def quote(profile, pk, raw_items, vendor_note=''):
    """price = us line ki kul qeemat."""
    items, total = clean_items(raw_items)
    minimum = Decimal(profile.min_order_amount or 0)
    if total < minimum:
        raise ParchiError(f'Aap ke store ka minimum order Rs. {minimum:,.0f} hai.', 'min_order', 400)
    with transaction.atomic():
        parchi = _lock(pk, vendor=profile.vendor)
        if parchi.status not in OPEN:
            raise ParchiError('Ye parchi ab band ho chuki hai.', 'bad_status')
        parchi.items, parchi.items_total = items, total
        parchi.delivery_fee = Decimal(profile.delivery_fee or 0)
        parchi.vendor_note = str(vendor_note or '').strip()[:300]
        parchi.status, parchi.quoted_at = 'quoted', now()
        parchi.save()
        _push_customer(parchi, '🧾 Your list has been priced',
                       f'{profile.business_name}: total Rs. {total + parchi.delivery_fee:,.0f}. Open the app to confirm.')
    return parchi


def reject(profile, pk, reason=''):
    with transaction.atomic():
        parchi = _lock(pk, vendor=profile.vendor)
        if parchi.status not in OPEN:
            raise ParchiError('Ye parchi ab band ho chuki hai.', 'bad_status')
        parchi.status = 'rejected'
        parchi.vendor_note = str(reason or '').strip()[:300]
        parchi.save(update_fields=['status', 'vendor_note'])
        _push_customer(parchi, '❌ Your list was not accepted',
                       parchi.vendor_note or f'{profile.business_name} could not take this order.')
    return parchi


def as_json(parchi, media_url, **extra):
    order = parchi.order
    return {
        'id': parchi.pk, 'status': parchi.status, 'status_label': parchi.get_status_display(),
        'image': media_url(parchi.image), 'note': parchi.note, 'vendor_note': parchi.vendor_note,
        'items': parchi.items, 'items_total': float(parchi.items_total),
        'delivery_fee': float(parchi.delivery_fee), 'total': float(parchi.items_total + parchi.delivery_fee),
        'order_id': order.pk if order else None, 'order_no': order.order_no if order else '',
        'created_at': parchi.created_at.isoformat(), **extra,
    }
