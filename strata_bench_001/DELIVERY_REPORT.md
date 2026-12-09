# STRATA Benchmark 001 — Delivery Report

## Files created or modified
- **Created:** `strata_bench_001/shopping_cart.py` (new module implementing `calculate_total`)
- **Created:** `strata_bench_001/test_shopping_cart.py` (automated tests)
- **Created:** `strata_bench_001/DELIVERY_REPORT.md` (this report)
- **Modified:** None outside `strata_bench_001/` directory

## Bugs and design decisions

### Design decisions
- **Rounding policy:** Used Python `decimal.Decimal` with `ROUND_HALF_UP` and quantized to 2 decimal places. All monetary calculations go through Decimal to avoid floating-point precision issues. The function returns a `float` of the rounded value for compatibility.
- **Exception type:** Created custom `CartError(ValueError)` for all validation errors to provide predictable, specific exceptions as requested.
- **Input validation:** Strict validation for missing fields, wrong types (name must be str), negative values, NaN/inf (checked for floats and Decimal). Discount/tax must be in 0-100 inclusive.
- **Input immutability:** The function never mutates input items or their dictionaries - only reads values.
- **Empty cart:** Returns `0.00` (as float).
- **Items type:** Accepts `list` or `tuple` of item dicts.
- **Quantity:** Validated as non-negative number (no restriction to integers, as quantity could be fractional in general case).

### Bugs found/fixed during development
- None - implementation passed all tests on first run after writing tests.

## Exact test command and observed results
```bash
cd /home/pedrp/.traycer/worktrees/local__foodtruck-ops__30f7087a4a/t12-mock-adapters/strata_bench_001
python -m unittest test_shopping_cart
```

**Observed results:**
```
........................
----------------------------------------------------------------------
Ran 24 tests in 0.001s

OK
```

Exit code: 0

## Test coverage
Tests include:
- Normal cases (single/multiple items)
- Discount only, tax only, discount + tax
- Empty cart (list and tuple)
- Boundary percentages (0, 100 for discount and tax)
- Floating-point edge cases (0.1 * 3)
- Rounding behavior
- Input immutability
- Invalid inputs: negative price/quantity, missing fields, wrong types
- NaN and infinity rejection (price)
- Discount/tax out of range (-1, 101)
- None items, non-list items
- Item not a dict

## Remaining limitations
- Quantity is not required to be an integer (accepts floats) - this is reasonable for flexibility but may not match all real-world expectations.
- No support for currency/currency codes.
- The function returns `float`; while rounded to 2 decimals, floating point representation is still float (tests use `assertAlmostEqual` which is fine).
- No validation that quantity is not zero? Zero quantity is allowed (would contribute 0 to subtotal) - not specified as invalid, so not rejected.

## Completion status
**Task completed successfully.** Implementation and tests exist on disk, all tests executed successfully (24/24 passed), delivery report describes observed results accurately. No unrelated files modified.
