from shop.pricing.discount import apply_discount
from shop.pricing.tax import add_tax
from shop.util.money import round_money


def discounted_subtotal(cart, code):
    return apply_discount(cart.subtotal(), code)


def checkout_total(cart, code=None, tax_rate=0.0):
    total = discounted_subtotal(cart, code)
    if code:
        total = apply_discount(total, code)
    return round_money(add_tax(total, tax_rate))
