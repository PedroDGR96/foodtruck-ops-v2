"""
Shopping cart module for STRATA Benchmark 001.

Rounding policy: Monetary values are rounded to two decimal places using
banker's rounding? Or ROUND_HALF_UP. Using Decimal with ROUND_HALF_UP for
predictable monetary rounding.
"""
from decimal import Decimal, ROUND_HALF_UP, InvalidOperation
import math


class CartError(ValueError):
    """Base exception for cart validation errors."""
    pass


def _to_decimal(value, field_name):
    """Convert value to Decimal, rejecting NaN and infinity."""
    if isinstance(value, float):
        if math.isnan(value) or math.isinf(value):
            raise CartError(f"{field_name} cannot be NaN or infinite")
    try:
        # Handle int/float/str
        d = Decimal(str(value))
    except (InvalidOperation, TypeError, ValueError):
        raise CartError(f"{field_name} must be a valid number")
    if d.is_nan() or d.is_infinite():
        raise CartError(f"{field_name} cannot be NaN or infinite")
    return d


def calculate_total(items, discount_percent=0, tax_percent=0):
    """
    Calculate cart total.
    
    Args:
        items: List of dicts with 'name', 'price', 'quantity'
        discount_percent: Percentage discount (0-100 inclusive)
        tax_percent: Percentage tax (0-100 inclusive)
    
    Returns:
        Total rounded to two decimal places (float)
    """
    if items is None:
        raise CartError("items cannot be None")
    if not isinstance(items, (list, tuple)):
        raise CartError("items must be a list or tuple")
    
    # Validate discount and tax
    discount_d = _to_decimal(discount_percent, "discount_percent")
    tax_d = _to_decimal(tax_percent, "tax_percent")
    
    if discount_d < 0 or discount_d > 100:
        raise CartError("discount_percent must be between 0 and 100 inclusive")
    if tax_d < 0 or tax_d > 100:
        raise CartError("tax_percent must be between 0 and 100 inclusive")
    
    # Handle empty cart
    if len(items) == 0:
        total = Decimal('0.00')
        return float(total.quantize(Decimal('0.01'), rounding=ROUND_HALF_UP))
    
    subtotal = Decimal('0')
    
    for i, item in enumerate(items):
        if not isinstance(item, dict):
            raise CartError(f"item at index {i} must be a dictionary")
        # Check required fields
        if 'name' not in item or 'price' not in item or 'quantity' not in item:
            raise CartError(f"item at index {i} missing required fields (name, price, quantity)")
        # Validate types
        if not isinstance(item['name'], str):
            raise CartError(f"item at index {i} name must be a string")
        price_d = _to_decimal(item['price'], f"item at index {i} price")
        quantity_d = _to_decimal(item['quantity'], f"item at index {i} quantity")
        
        if price_d < 0:
            raise CartError(f"item at index {i} price cannot be negative")
        if quantity_d < 0:
            raise CartError(f"item at index {i} quantity cannot be negative")
        # Quantity should typically be integer, but requirement says "quantity" - could be float?
        # Check if it's a whole number for quantity? "quantity" usually integer, but be flexible
        # Just ensure it's not negative
        
        subtotal += price_d * quantity_d
    
    # Apply discount to subtotal
    discount_amount = subtotal * discount_d / Decimal('100')
    discounted = subtotal - discount_amount
    
    # Apply tax to discounted subtotal
    tax_amount = discounted * tax_d / Decimal('100')
    total = discounted + tax_amount
    
    # Round to two decimal places
    rounded = total.quantize(Decimal('0.01'), rounding=ROUND_HALF_UP)
    return float(rounded)
