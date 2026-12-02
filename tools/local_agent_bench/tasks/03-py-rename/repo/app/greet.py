from app.users import fetch_user


def greeting(user_id):
    name = fetch_user(user_id)
    return f"hello {name}" if name else "hello stranger"
