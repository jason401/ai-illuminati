CODES = {"SAVE10": 0.10, "SAVE25": 0.25}


def rate(code):
    return CODES.get(code, 0.0)
