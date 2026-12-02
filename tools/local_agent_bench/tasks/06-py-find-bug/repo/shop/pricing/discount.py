from shop.pricing.codes import rate


def apply_discount(total, code):
    """Return the total after the discount code."""
    return total * (1 - rate(code))
