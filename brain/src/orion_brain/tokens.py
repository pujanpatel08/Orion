import math


def estimate_tokens(text: str) -> int:
    return math.ceil(len(text) / 3.5)
