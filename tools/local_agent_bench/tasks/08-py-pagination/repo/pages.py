import math


def page_count(total, per_page):
    if per_page <= 0:
        raise ValueError("per_page must be positive")
    return math.floor(total / per_page)


def page(items, number, per_page):
    """Items on page `number` (1-based)."""
    start = number * per_page
    return items[start:start + per_page]
