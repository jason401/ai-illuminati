import unittest
from shop.cart.cart import Cart
from shop.cart.checkout import checkout_total


class CheckoutTest(unittest.TestCase):
    def cart(self):
        c = Cart()
        c.add("x", 1, price=100.0)
        return c

    def test_no_code(self):
        self.assertEqual(checkout_total(self.cart()), 100.0)

    def test_code_once(self):
        self.assertEqual(checkout_total(self.cart(), "SAVE10"), 90.0)

    def test_code_and_tax(self):
        self.assertEqual(checkout_total(self.cart(), "SAVE25", tax_rate=0.1), 82.5)


if __name__ == "__main__":
    unittest.main()
