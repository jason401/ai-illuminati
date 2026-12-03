"""Category rules: a memo is put in the first category whose words it contains."""

RULES = [
    ("groceries", ('market', 'grocer', 'bakery', 'butcher',)),
    ("transport", ('train', 'caltrain', 'bus', 'taxi', 'fuel',)),
    ("housing", ('rent', 'mortgage', 'electric', 'water', 'gas bill',)),
    ("eating out", ('cafe', 'restaurant', 'pizza', 'sushi', 'coffee',)),
    ("health", ('pharmacy', 'doctor', 'dentist', 'clinic',)),
    ("fun", ('cinema', 'concert', 'game', 'museum',)),
    ("salary", ('payroll', 'salary', 'wage',)),
    ("gifts", ('gift', 'present', 'flowers',)),
    ("travel", ('hotel', 'flight', 'airbnb',)),
    ("fees", ('fee', 'interest', 'charge',)),
]


def categorize(memo, rules=RULES):
    """The category of a memo, or 'other'."""
    text = memo.lower()
    for category, words in rules:
        if any(word in text for word in words):
            return category
    return "other"


def categorize_all(entries, rules=RULES):
    """Sets the category of every entry that has none, and returns how many were set."""
    count = 0
    for entry in entries:
        if not entry.category:
            entry.category = categorize(entry.memo, rules)
            count += 1
    return count


def add_rule(rules, category, *words):
    """A new rule list with the words added to category (made when missing)."""
    new = [(c, tuple(w)) for c, w in rules]
    for index, (c, w) in enumerate(new):
        if c == category:
            new[index] = (c, w + tuple(words))
            return new
    return new + [(category, tuple(words))]


def categories(rules=RULES):
    return [c for c, _ in rules] + ["other"]
