import unittest
import math
from shopping_cart import calculate_total, CartError


class TestShoppingCart(unittest.TestCase):
    def test_normal_case(self):
        items = [
            {'name': 'Apple', 'price': 1.00, 'quantity': 3},
            {'name': 'Banana', 'price': 0.50, 'quantity': 2},
        ]
        # subtotal = 3.00 + 1.00 = 4.00
        self.assertAlmostEqual(calculate_total(items), 4.00, places=2)
    
    def test_normal_with_discount(self):
        items = [{'name': 'Item', 'price': 100.00, 'quantity': 1}]
        # 100 - 10% = 90
        self.assertAlmostEqual(calculate_total(items, discount_percent=10), 90.00, places=2)
    
    def test_normal_with_tax(self):
        items = [{'name': 'Item', 'price': 100.00, 'quantity': 1}]
        # 100 + 10% tax = 110
        self.assertAlmostEqual(calculate_total(items, tax_percent=10), 110.00, places=2)
    
    def test_discount_and_tax(self):
        items = [{'name': 'Item', 'price': 100.00, 'quantity': 1}]
        # 100 - 10% = 90, + 8% tax = 97.2
        self.assertAlmostEqual(calculate_total(items, discount_percent=10, tax_percent=8), 97.20, places=2)
    
    def test_empty_cart(self):
        self.assertAlmostEqual(calculate_total([]), 0.00, places=2)
    
    def test_empty_cart_tuple(self):
        self.assertAlmostEqual(calculate_total(()), 0.00, places=2)
    
    def test_boundary_discount_zero(self):
        items = [{'name': 'Item', 'price': 50.00, 'quantity': 2}]
        self.assertAlmostEqual(calculate_total(items, discount_percent=0), 100.00, places=2)
    
    def test_boundary_discount_hundred(self):
        items = [{'name': 'Item', 'price': 50.00, 'quantity': 2}]
        self.assertAlmostEqual(calculate_total(items, discount_percent=100), 0.00, places=2)
    
    def test_boundary_tax_zero(self):
        items = [{'name': 'Item', 'price': 10.00, 'quantity': 1}]
        self.assertAlmostEqual(calculate_total(items, tax_percent=0), 10.00, places=2)
    
    def test_boundary_tax_hundred(self):
        items = [{'name': 'Item', 'price': 10.00, 'quantity': 1}]
        # 10 + 100% = 20
        self.assertAlmostEqual(calculate_total(items, tax_percent=100), 20.00, places=2)
    
    def test_floating_point_edge_cases(self):
        items = [{'name': 'Item', 'price': 0.1, 'quantity': 3}]  # 0.3
        result = calculate_total(items)
        self.assertAlmostEqual(result, 0.30, places=2)
    
    def test_rounding(self):
        items = [{'name': 'Item', 'price': 1.234, 'quantity': 1}]
        # 1.234 rounded to 2 decimals with ROUND_HALF_UP
        result = calculate_total(items)
        self.assertAlmostEqual(result, 1.23, places=2)  # or 1.23 depending
    
    def test_input_immutability(self):
        items = [
            {'name': 'Apple', 'price': 1.00, 'quantity': 3},
        ]
        original = [dict(i) for i in items]
        calculate_total(items, discount_percent=10, tax_percent=5)
        self.assertEqual(items, original)
    
    def test_reject_negative_price(self):
        items = [{'name': 'Bad', 'price': -1.00, 'quantity': 1}]
        with self.assertRaises(CartError):
            calculate_total(items)
    
    def test_reject_negative_quantity(self):
        items = [{'name': 'Bad', 'price': 1.00, 'quantity': -1}]
        with self.assertRaises(CartError):
            calculate_total(items)
    
    def test_reject_missing_fields(self):
        with self.assertRaises(CartError):
            calculate_total([{'name': 'Bad', 'price': 1.00}])  # missing quantity
        with self.assertRaises(CartError):
            calculate_total([{'price': 1.00, 'quantity': 1}])  # missing name
        with self.assertRaises(CartError):
            calculate_total([{'name': 'Bad', 'quantity': 1}])  # missing price
    
    def test_reject_invalid_types(self):
        with self.assertRaises(CartError):
            calculate_total([{'name': 123, 'price': 1.00, 'quantity': 1}])
        with self.assertRaises(CartError):
            calculate_total([{'name': 'Bad', 'price': 'x', 'quantity': 1}])
        with self.assertRaises(CartError):
            calculate_total([{'name': 'Bad', 'price': 1.00, 'quantity': 'x'}])
    
    def test_reject_nan(self):
        items = [{'name': 'Bad', 'price': float('nan'), 'quantity': 1}]
        with self.assertRaises(CartError):
            calculate_total(items)
    
    def test_reject_infinity(self):
        items = [{'name': 'Bad', 'price': float('inf'), 'quantity': 1}]
        with self.assertRaises(CartError):
            calculate_total(items)
        items = [{'name': 'Bad', 'price': -float('inf'), 'quantity': 1}]
        with self.assertRaises(CartError):
            calculate_total(items)
    
    def test_reject_discount_out_of_range(self):
        items = [{'name': 'Item', 'price': 10.00, 'quantity': 1}]
        with self.assertRaises(CartError):
            calculate_total(items, discount_percent=-1)
        with self.assertRaises(CartError):
            calculate_total(items, discount_percent=101)
    
    def test_reject_tax_out_of_range(self):
        items = [{'name': 'Item', 'price': 10.00, 'quantity': 1}]
        with self.assertRaises(CartError):
            calculate_total(items, tax_percent=-1)
        with self.assertRaises(CartError):
            calculate_total(items, tax_percent=101)
    
    def test_reject_none_items(self):
        with self.assertRaises(CartError):
            calculate_total(None)
    
    def test_reject_non_list_items(self):
        with self.assertRaises(CartError):
            calculate_total('not a list')
        with self.assertRaises(CartError):
            calculate_total(123)
    
    def test_item_not_dict(self):
        with self.assertRaises(CartError):
            calculate_total(['not a dict'])


if __name__ == '__main__':
    unittest.main()
