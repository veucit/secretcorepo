"""Safety rules: the auto-submit gate, what counts as a payment/moderation/error prompt, and
that every click stays inside the Save to Roblox window."""

import re

ARM_WORD = "SUBMIT"

FEE = re.compile(r"robux|purchase|\bbuy\b|\bpay|payment|\bfee\b|R\$|confirm.*(upload|cost)", re.I)
MODERATION = re.compile(r"moderat|under review|pending review|terms of use|community standards", re.I)
ERROR = re.compile(r"error|failed|failure|invalid|unable|couldn'?t|could not|not allowed|rejected|try again|problem|warning", re.I)


class AutoSubmit:
    """Off by default. Turned on only by typing SUBMIT, for this run only (never saved)."""

    def __init__(self):
        self.armed = False

    def arm(self, typed):
        self.armed = (typed or "").strip() == ARM_WORD
        return self.armed

    def disarm(self):
        self.armed = False


def classify(texts):
    """Returns ("fee"|"moderation"|"error", text) for the first worrying text, else (None, None).
    Payment wins over moderation, which wins over errors."""
    texts = [t for t in texts if t and t.strip()]
    for kind, rx in (("fee", FEE), ("moderation", MODERATION), ("error", ERROR)):
        for t in texts:
            if rx.search(t):
                return kind, t.strip()
    return None, None


STOP_MESSAGES = {
    "fee": "Roblox is asking about a payment or fee:\n\"{text}\"\nI never confirm payments. Read it and click it yourself if it's right.",
    "moderation": "Roblox showed a moderation message:\n\"{text}\"\nRead it before going on.",
    "error": "Roblox showed a problem:\n\"{text}\"\nFix it in Studio, then press Fill again.",
    "window": "A new window popped up: \"{text}\".\nI stopped so you can read it.",
}


def stop_message(kind, text):
    return STOP_MESSAGES[kind].format(text=text)


def inside(point, rect, margin=2):
    x, y = point
    left, top, right, bottom = rect
    return left - margin <= x <= right + margin and top - margin <= y <= bottom + margin
