USERS = {1: "ada", 2: "grace"}


def fetch_user(user_id):
    """Return the user name for an id, or None."""
    return USERS.get(user_id)
