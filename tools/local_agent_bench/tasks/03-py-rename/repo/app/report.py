from app import users


def report(ids):
    return [users.fetch_user(i) or "?" for i in ids]
