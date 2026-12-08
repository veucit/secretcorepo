"""The safety rules, kept apart from Windows so they can be tested anywhere.

NORMAL mode (always the mode at start). The remote AI can:
  * see Roblox Studio's own windows, click / scroll where Studio is on top, paste text, press
    a short list of harmless keys while Studio is in front.
It can never:
  * click anything whose name says Submit / Upload / Buy / Purchase / Pay / Confirm / Publish /
    Robux / price / sale / OK / Save / Delete (except the Explorer menu item "Save to Roblox..."),
  * click inside a "no-click zone" Noah marked himself (for buttons Windows can't name),
  * press Enter, Space or Delete,
  * do anything while a purchase / payment window is showing, or while paused.

FULL ACCESS mode (only Noah can turn it on, on the PC, for a time limit). The lists above are
lifted - the AI can click Submit and pay upload fees - and, if Noah ticks "whole computer", it
can see and click every app, not just Studio. Still EXCEPT the hard blocks Noah keeps ticked
in control_settings.json ("full_access_hard_blocks"):
  * prices_and_sales: price / sale / sell / on sale / off sale controls
  * buy_robux_premium: buying Robux or Premium, real-money billing screens (these also lock)
  * delete: Delete menu items and the Delete key
"""

import re

# Words that block a click on the control under the mouse (whole words, any case).
DEFAULT_BLOCKED_CLICK_WORDS = [
    "submit", "upload", "buy", "purchase", "pay", "payment", "confirm", "publish", "checkout",
    "robux", "r\\$", "price", "sell", "sale", "on sale", "place order", "subscribe", "premium",
    "delete", "remove", "cut", "create",
]

# Buttons blocked when this is their WHOLE name (a fee confirmation may just say "OK").
DEFAULT_BLOCKED_EXACT_NAMES = ["ok", "yes", "save", "continue", "accept", "agree", "done", "finish", "apply"]

# Menu items always allowed (Studio's Explorer right-click > ["Save / Export" >] "Save to Roblox...").
ALLOWED_MENU_ITEMS = {"save to roblox", "save to roblox...", "save to roblox…",
                      # the submenu it sits in on newer Studio: opening it only shows more items
                      "save / export", "save/export", "save & export", "save and export"}

# Words that, anywhere in a Studio pop-up, lock everything until Noah resumes.
DEFAULT_LOCK_WORDS = [
    "purchase", "buy now", "payment", "pay now", "checkout", "insufficient", "confirm purchase",
    "billing", "credit card",
]

# Hard blocks that stay on in Full Access unless Noah unticks them.
HARD_BLOCK_CLICK_WORDS = {
    "prices_and_sales": ["price", "prices", "pricing", "sale", "on sale", "off sale", "for sale", "sell", "selling", "limited"],
    "buy_robux_premium": ["buy robux", "get robux", "robux packages?", "premium", "subscribe", "subscription", "membership"],
    "delete": ["delete", "remove", "cut", "destroy"],
}
# In Full Access only real-money screens lock (paying an upload fee in Robux is allowed).
HARD_BLOCK_LOCK_WORDS = {
    "buy_robux_premium": ["buy robux", "get robux", "premium", "billing", "credit card", "payment method", "insufficient", "add funds", "gift card"],
}
HARD_BLOCK_KEYS = {"delete": {"delete", "shift+delete", "ctrl+x", "ctrl+delete"}}
# ...and any key combo ending in one of these (Backspace deletes the selection in Studio's Explorer).
HARD_BLOCK_LAST_KEYS = {"delete": {"delete", "backspace"}}
# Whole-computer Full Access: in apps that aren't Studio (a browser...), real-money buttons stay blocked.
NON_STUDIO_HARD_WORDS = ["buy", "buy now", "pay", "pay now", "payment", "checkout", "purchase", "place order",
                         "subscribe", "add to cart", "add funds", "order now", "donate", "send money", "transfer"]
DEFAULT_HARD_BLOCKS = {"prices_and_sales": True, "buy_robux_premium": True, "delete": True}

# Keys the AI may press in Normal mode. Enter and Space (could press Submit), Delete and Backspace
# (both delete the selection in Studio's Explorer) are deliberately missing. To fix text, use
# ctrl+a and type it again.
ALLOWED_KEYS = {
    "tab", "shift+tab", "escape", "up", "down", "left", "right", "home",
    "end", "pageup", "pagedown", "ctrl+a", "ctrl+c", "ctrl+z", "ctrl+y", "f2", "ctrl+home", "ctrl+end",
    "shift+up", "shift+down", "shift+left", "shift+right", "shift+home", "shift+end",
}
# Never, in any mode: leaving Studio / touching Windows.
NEVER_KEYS_PREFIXES = ("win", "alt+tab", "alt+f4", "ctrl+alt", "ctrl+shift+escape", "ctrl+escape")

KEY_ALIASES = {"esc": "escape", "del": "delete", "pgup": "pageup", "pgdn": "pagedown", "control": "ctrl",
               "return": "enter", "spacebar": "space", "windows": "win", "super": "win", "cmd": "win"}
KNOWN_KEYS = {
    "enter", "space", "tab", "escape", "backspace", "delete", "insert", "up", "down", "left", "right",
    "home", "end", "pageup", "pagedown", *[f"f{i}" for i in range(1, 13)],
    *"abcdefghijklmnopqrstuvwxyz0123456789", "win",
}

# Control types whose name describes what a click does (we look at the element under the
# mouse and climb to the nearest of these - never to the whole window, whose title may
# contain "Upload").
CLICKABLE_TYPES = {"Button", "SplitButton", "Hyperlink", "MenuItem", "CheckBox", "RadioButton", "TabItem", "ListItem"}

# Words that mark a click as spending Robux in Full Access (counted against the budget).
# the Robux icon before the number is read as almost anything: "@", "©", "◎", "O", "R$"...
_FEE_RE = re.compile(r"^[^\w\s]{0,3}\s?(?:[OoQRr][^\w\s]{0,2}\s?)?(\d{1,3}(?:[,.]\d{3})*|\d{1,6})\W{0,2}$")


def fee_number(text):
    """A bare Robux amount ("80", "R$ 80" read as "80", "1,000") - the upload fee button's only text."""
    t = (text or "").strip()
    t = re.sub(r"\s*(?:robux|r\$)\W{0,2}$", "", t, flags=re.I)  # "80 Robux"
    t = re.sub(r"(?<=\d)[Oo]", "0", t)  # "8O": a zero read as the letter O
    t = re.sub(r"(?<=\d)[lI|]", "1", t)
    m = _FEE_RE.match(t)
    return int(re.sub(r"[,.]", "", m.group(1))) if m else None


SPEND_WORDS = ["submit", "upload", "buy", "purchase", "pay", "confirm", "checkout", "create"]

# Clicking a row in a tree/list is safe whatever the row is called (an item named "Buzz Cut Black"
# must not look like the Cut command); menus and buttons are still checked.
NAME_ONLY_TYPES = {"TreeItem", "DataItem"}

MAX_TEXT = 6000


def _word_regex(words):
    parts = [w if ("\\" in w or "?" in w) else re.escape(w) for w in words]
    return re.compile(r"(?<![a-z0-9])(" + "|".join(parts) + r")(?![a-z0-9])", re.I)


class Policy:
    def __init__(self, blocked_click_words=None, lock_words=None, blocked_exact_names=None, hard_blocks=None):
        self.click_words = list(blocked_click_words or DEFAULT_BLOCKED_CLICK_WORDS)
        self.exact = {n.lower() for n in (blocked_exact_names or DEFAULT_BLOCKED_EXACT_NAMES)}
        self.lock_words = list(lock_words or DEFAULT_LOCK_WORDS)
        self.hard = dict(DEFAULT_HARD_BLOCKS)
        self.hard.update({k: bool(v) for k, v in (hard_blocks or {}).items() if k in DEFAULT_HARD_BLOCKS})
        self._click_re = _word_regex(self.click_words)
        self._lock_re = _word_regex(self.lock_words)
        hard_click = [w for k, ws in HARD_BLOCK_CLICK_WORDS.items() if self.hard.get(k) for w in ws]
        hard_lock = [w for k, ws in HARD_BLOCK_LOCK_WORDS.items() if self.hard.get(k) for w in ws]
        self._hard_click_re = _word_regex(hard_click) if hard_click else None
        self._hard_lock_re = _word_regex(hard_lock) if hard_lock else None
        self._spend_re = _word_regex(SPEND_WORDS)
        self._non_studio_re = _word_regex(NON_STUDIO_HARD_WORDS)

    def hard_block_names(self):
        return [k for k, v in self.hard.items() if v]

    def blocked_click(self, chain, mode="normal", studio=True):
        """chain: [(name, control_type), ...] from the element under the mouse upwards.
        Returns the offending text, or None. Checks the element itself and the nearest
        clickable ancestor (up to 4 levels), stopping at a Window/Pane.
        studio=False (whole-computer Full Access, another app): real-money buttons are blocked too."""
        if not chain:
            return None
        if not studio:
            for name, ctype in chain[:5]:
                if name and self._non_studio_re.search(name):
                    return name
        if chain[0][1] in NAME_ONLY_TYPES:
            return None

        def allowed_menu(name, ctype):
            return ctype == "MenuItem" and (name or "").strip().lower() in ALLOWED_MENU_ITEMS

        def bad(name, ctype):
            n = (name or "").strip()
            if mode == "full":
                return bool(self._hard_click_re and self._hard_click_re.search(n))
            if allowed_menu(n, ctype):
                return False
            return bool(self._click_re.search(n)) or n.lower().rstrip(".!") in self.exact

        name, ctype = chain[0]
        if allowed_menu(name, ctype) and mode != "full":
            return None
        if bad(name, ctype):
            return name
        for name, ctype in chain[1:5]:
            if ctype in ("Window", "Pane"):
                break
            if ctype in CLICKABLE_TYPES:
                return name if bad(name, ctype) else None
        return None

    def spend_click(self, chain):
        """In Full Access: the name of the button if this click may spend Robux, else None."""
        for name, ctype in (chain or [])[:5]:
            if ctype in ("Window", "Pane"):
                break
            if name and self._spend_re.search(name):
                return name
        return None

    def lock_text(self, texts, mode="normal"):
        rx = self._hard_lock_re if mode == "full" else self._lock_re
        if rx is None:
            return None
        for t in texts:
            if t and rx.search(t):
                return t
        return None

    def key_allowed(self, key, mode="normal", whole_computer=False):
        k = normalize_key(key)
        if mode != "full":
            return k in ALLOWED_KEYS
        if self.hard.get("delete") and k and k.split("+")[-1] in HARD_BLOCK_LAST_KEYS["delete"]:
            return False
        if not k:
            return False
        if whole_computer:
            # Whole-computer Full Access: Windows keys, Alt+Tab etc. are allowed (only the
            # hard blocks below still apply).
            if k in ("ctrl+alt+delete",):
                return False
        elif any(k == p or k.startswith(p + "+") or k.startswith(p) for p in NEVER_KEYS_PREFIXES):
            return False
        if self.hard.get("delete") and k in HARD_BLOCK_KEYS["delete"]:
            return False
        last = k.split("+")[-1]
        if whole_computer:
            return last in KNOWN_KEYS or last == "tab"
        return last in KNOWN_KEYS and last != "win"


def normalize_key(key):
    parts = [p.strip().lower() for p in (key or "").replace(" ", "").split("+") if p.strip()]
    parts = [KEY_ALIASES.get(p, p) for p in parts]
    mods = [p for p in ("win", "ctrl", "shift", "alt") if p in parts]
    rest = [p for p in parts if p not in ("win", "ctrl", "shift", "alt")]
    return "+".join(mods + rest)


def key_allowed(key):
    """Normal-mode check (kept for callers that don't know about modes)."""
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


ROBUX_RE = re.compile(r"(?:(\d[\d,]*)\s*(?:robux|r\$))|(?:(?:robux|r\$)\s*(\d[\d,]*))", re.I)


def robux_amount(texts):
    """The largest Robux amount mentioned in the texts (a fee shown in a confirm window), or None."""
    best = None
    for t in texts or []:
        for m in ROBUX_RE.finditer(t or ""):
            v = int((m.group(1) or m.group(2)).replace(",", ""))
            best = v if best is None else max(best, v)
    return best
