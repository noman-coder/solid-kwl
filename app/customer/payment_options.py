"""Shop payment options.

COD is always available. JazzCash / EasyPaisa show when their number is set in company
settings (CompanyInfo.jazzcash_number / easypaisa_number).
No online gateway: the customer sends the payment to that number.
"""
from ..models import CompanyInfo


def get_payment_options():
    """Returns (methods, numbers).
    methods = [(value, label, description), ...]   numbers = {'jazzcash': '03..', ...}"""
    company = CompanyInfo.objects.first()
    methods = [('cod', '💵 Cash on Delivery', 'Pay cash at your door')]
    numbers = {}

    jazz = ((getattr(company, 'jazzcash_number', '') or '').strip()) if company else ''
    easy = ((getattr(company, 'easypaisa_number', '') or '').strip()) if company else ''

    if jazz:
        methods.append(('jazzcash', '📱 JazzCash', "Send payment to the company's JazzCash number"))
        numbers['jazzcash'] = jazz
    if easy:
        methods.append(('easypaisa', '📱 EasyPaisa', "Send payment to the company's EasyPaisa number"))
        numbers['easypaisa'] = easy
    return methods, numbers


def clean_payment_method(value):
    """Only accept a method that is currently available; otherwise 'cod'."""
    methods, _ = get_payment_options()
    return value if value in [m[0] for m in methods] else 'cod'
