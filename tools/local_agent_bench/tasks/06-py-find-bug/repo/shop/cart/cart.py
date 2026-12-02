from shop.catalog.items import price_of


class Cart:
    def __init__(self):
        self.lines = []

    def add(self, sku, quantity=1, price=None):
        self.lines.append((sku, quantity, price if price is not None else price_of(sku)))

    def subtotal(self):
        return sum(quantity * price for _, quantity, price in self.lines)
