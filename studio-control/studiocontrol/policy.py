"""The safety rules, kept apart from Windows so they can be tested anywhere.

The remote AI can only:
  * see screenshots of Roblox Studio's own windows,
  * click / scroll where Roblox Studio is the window on top at that spot,
  * paste text and press a short list of harmless keys while Studio is in front.

It can never:
  * click anything whose name says Submit / Upload / Buy / Purchase / Pay / Confirm / Publish /
    Robux / price / sale (Windows accessibility tells us the name of what's under the mouse),
  * click inside a "no-click zone" Noah marked himself (for buttons Windows can't name),
  * press Enter or Space (either could press the default / focused button, e.g. Submit),
  * do anything at all while a purchase / payment window is showing, or while paused.
"""

import re

# Words that block a click on the control under the mouse (whole words, any case).
DEFAULT_BLOCKED_CLICK_WORDS = [
    "submit", "upload", "buy", "purchase", "pay", "payment", "confirm", "publish", "checkout",
    "robux", "r\\$", "price", "sell", "sale", "on sale", "place order", "subscribe", "premium",
    "delete", "remove", "cut",
]

# Buttons blocked when this is their WHOLE name (a fee confirmation may just say "OK").
DEFAULT_BLOCKED_EXACT_NAMES = ["ok", "yes", "save", "continue", "accept", "agree", "done", "finish", "apply"]

# Words that, anywhere in a Studio pop-up, lock everything until Noah resumes.
DEFAULT_LOCK_WORDS = [
    "purchase", "buy now", "payment", "pay now", "checkout", "insufficient", "confirm purchase",
    "billing", "credit card",
]

# Keys the AI may press. Enter and Space (could press Submit) and Delete (could delete
# Noah's originals in the Explorer) are deliberately missing.
ALLOWED_KEYS = {
    "tab", "shift+tab", "escape", "backspace", "up", "down", "left", "right", "home",
    "end", "pageup", "pagedown", "ctrl+a", "ctrl+c", "ctrl+z", "ctrl+y", "f2", "ctrl+home", "ctrl+end",
    "shift+up", "shift+down", "shift+left", "shift+right", "shift+home", "shift+end",
}

KEY_ALIASES = {"esc": "escape", "del": "delete", "pgup": "pageup", "pgdn": "pagedown", "control": "ctrl"}

# Control types whose name describes what a click does (we look at the element under the
# mouse and climb to the nearest of these - never to the whole window, whose title may
# contain "Upload").
CLICKABLE_TYPES = {"Button", "SplitButton", "Hyperlink", "MenuItem", "CheckBox", "RadioButton", "TabItem"}

MAX_TEXT = 6000


def _word_regex(words):
    parts = [w if "\\" in w else re.escape(w) for w in words]
    return re.compile(r"(?<![a-z0-9])(" + "|".join(parts) + r")(?![a-z0-9])", re.I)


class Policy:
    def __init__(self, blocked_click_words=None, lock_words=None, blocked_exact_names=None):
        self.click_words = list(blocked_click_words or DEFAULT_BLOCKED_CLICK_WORDS)
        self.exact = {n.lower() for n in (blocked_exact_names or DEFAULT_BLOCKED_EXACT_NAMES)}
        self.lock_words = list(lock_words or DEFAULT_LOCK_WORDS)
        self._click_re = _word_regex(self.click_words)
        self._lock_re = _word_regex(self.lock_words)

    def blocked_click(self, chain):
        """chain: [(name, control_type), ...] from the element under the mouse upwards.
        Returns the offending text, or None. Checks the element itself and the nearest
        clickable ancestor (up to 4 levels), stopping at a Window/Pane."""
        if not chain:
            return None
        def bad(name):
            n = (name or "").strip()
            return bool(self._click_re.search(n)) or n.lower().rstrip(".!") in self.exact

        name, _ = chain[0]
        if bad(name):
            return name
        for name, ctype in chain[1:5]:
            if ctype in ("Window", "Pane"):
                break
            if ctype in CLICKABLE_TYPES:
                return name if bad(name) else None
        return None

    def lock_text(self, texts):
        for t in texts:
            if t and self._lock_re.search(t):
                return t
        return None


def normalize_key(key):
    parts = [p.strip().lower() for p in (key or "").replace(" ", "").split("+") if p.strip()]
    parts = [KEY_ALIASES.get(p, p) for p in parts]
    mods = [p for p in ("ctrl", "shift", "alt") if p in parts]
    rest = [p for p in parts if p not in ("ctrl", "shift", "alt")]
    return "+".join(mods + rest)


def key_allowed(key):
    return normalize_key(key) in ALLOWED_KEYS


def inside(point, rect):
    x, y = point
    left, top, right, bottom = rect
    return left <= x < right and top <= y < bottom


def in_zone(point, window_title, window_rect, zones):
    """zones: [{"title", "dx", "dy", "w", "h"}] - offsets from the window's top-left corner."""
    x, y = point
    for z in zones:
        if z.get("title") != window_title:
            continue
        left = window_rect[0] + z["dx"]
        top = window_rect[1] + z["dy"]
        if inside((x, y), (left, top, left + z["w"], top + z["h"])):
            return z
    return None
