"""Cart for checkout: in Buy Now mode only that one product, otherwise the normal cart."""


def get_checkout_cart(request):
    """In Buy Now mode only that one product (the customer's real cart is kept safe);
    otherwise the normal cart."""
    if request.session.get('buy_now_mode'):
        item = request.session.get('buy_now_item')
        if item:
            return item
        request.session.pop('buy_now_mode', None)
        request.session.pop('buy_now_product_id', None)
        request.session.modified = True
    return request.session.get('cart', {})
