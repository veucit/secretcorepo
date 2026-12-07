"""Where things are in Studio's Save to Roblox window, learned once by hovering (never clicking).

Every spot is stored relative to the window's top-left corner, plus (when Windows exposes it)
the control's accessibility name/id so the helper can find it again even if the layout moves.
"""

import json
import os
from dataclasses import dataclass, field, asdict


@dataclass
class Spot:
    dx: int
    dy: int
    uia: dict = None  # {"name": ..., "control_type": ..., "automation_id": ...} or None


@dataclass
class Calibration:
    dialog_size: tuple = (0, 0)
    window_title: str = None  # title of the dialog window if Windows reported one
    anchor_image: str = None  # screenshot of the window's top-left area (fallback finder)
    spots: dict = field(default_factory=dict)  # title, description, category_dropdown, creator_dropdown, submit
    options: dict = field(default_factory=lambda: {"category": {}, "creator": {}})
    screen: tuple = (0, 0)
    version: int = 1

    REQUIRED = ("title", "description", "category_dropdown", "creator_dropdown", "submit")

    def missing(self, categories=(), creators=()):
        out = [k for k in self.REQUIRED if k not in self.spots]
        out += [f"category option '{c}'" for c in categories if c not in self.options["category"]]
        out += [f"group option '{c}'" for c in creators if c not in self.options["creator"]]
        return out

    def to_json(self):
        d = asdict(self)
        d["dialog_size"] = list(self.dialog_size)
        d["screen"] = list(self.screen)
        return json.dumps(d, indent=1)

    @classmethod
    def from_json(cls, text):
        d = json.loads(text)
        cal = cls()
        cal.dialog_size = tuple(d.get("dialog_size") or (0, 0))
        cal.window_title = d.get("window_title")
        cal.anchor_image = d.get("anchor_image")
        cal.screen = tuple(d.get("screen") or (0, 0))
        cal.spots = {k: Spot(**v) for k, v in (d.get("spots") or {}).items()}
        opts = d.get("options") or {}
        cal.options = {
            "category": {k: Spot(**v) for k, v in (opts.get("category") or {}).items()},
            "creator": {k: Spot(**v) for k, v in (opts.get("creator") or {}).items()},
        }
        return cal

    def save(self, path):
        with open(path, "w", encoding="utf-8") as f:
            f.write(self.to_json())

    @classmethod
    def load(cls, path):
        if not os.path.exists(path):
            return None
        with open(path, "r", encoding="utf-8") as f:
            return cls.from_json(f.read())


CORNER_TOLERANCE = 40  # px between hovered corners and the window Windows reports


class CalibrationSession:
    """Step-by-step: show `prompt`, then call capture() with the mouse position when Noah
    presses the capture hotkey. capture() returns an error string to repeat the step, or None."""

    def __init__(self, categories, creators):
        self.steps = [
            ("corner_tl", "Open Save to Roblox for any item in Studio.\nHover the mouse over the TOP-LEFT corner of that window and press Ctrl+Alt+C."),
            ("corner_br", "Now hover over its BOTTOM-RIGHT corner and press Ctrl+Alt+C."),
            ("title", "Hover over the box where the item's NAME / TITLE goes and press Ctrl+Alt+C."),
            ("description", "Hover over the DESCRIPTION box and press Ctrl+Alt+C."),
            ("category_dropdown", "Hover over the item type / CATEGORY dropdown (don't click) and press Ctrl+Alt+C."),
        ]
        for c in categories:
            self.steps.append((f"option:category:{c}", f"Click the category dropdown open yourself, hover over \"{c}\" in the list and press Ctrl+Alt+C.\n(Then pick it or press Esc to close the list.)"))
        self.steps.append(("creator_dropdown", "Hover over the CREATOR / group dropdown (don't click) and press Ctrl+Alt+C."))
        for c in creators:
            self.steps.append((f"option:creator:{c}", f"Click the creator dropdown open yourself, hover over \"{c}\" and press Ctrl+Alt+C.\n(Then pick it or press Esc.)"))
        self.steps.append(("submit", "Hover over the SUBMIT / UPLOAD button - DON'T click it - and press Ctrl+Alt+C."))
        self.index = 0
        self.cal = Calibration()
        self.tl = None
        self.window = None
        self.origin = None
        self.rect = None
        self.needs_anchor = None  # (left, top, width, height) to screenshot after the corners

    @property
    def done(self):
        return self.index >= len(self.steps)

    @property
    def prompt(self):
        if self.done:
            return "Calibration finished."
        return f"Step {self.index + 1} of {len(self.steps)}: " + self.steps[self.index][1]

    def capture(self, pos, uia=None, window=None):
        """pos = (x, y) mouse position. uia = accessibility info of the control under the mouse.
        window = {"title": str, "rect": (l, t, r, b)} of the window under the mouse, if known."""
        key = self.steps[self.index][0]
        x, y = int(pos[0]), int(pos[1])
        if key == "corner_tl":
            self.tl = (x, y)
            self.window = window if window and window.get("title") and window.get("rect") else None
        elif key == "corner_br":
            if x - self.tl[0] < 100 or y - self.tl[1] < 100:
                return "That's not below-right of the first corner. Hover the BOTTOM-RIGHT corner of the same window."
            self.rect = (self.tl[0], self.tl[1], x, y)
            self.cal.window_title = None
            if self.window:
                # Trust the window Windows reported only if it matches the corners Noah showed.
                wl, wt, wr, wb = self.window["rect"]
                near = lambda a, b: abs(a - b) <= CORNER_TOLERANCE  # noqa: E731
                if near(wl, self.tl[0]) and near(wt, self.tl[1]) and near(wr, x) and near(wb, y):
                    self.rect = (wl, wt, wr, wb)
                    self.cal.window_title = self.window["title"]
            self.origin = (self.rect[0], self.rect[1])
            self.cal.dialog_size = (self.rect[2] - self.rect[0], self.rect[3] - self.rect[1])
            w = min(320, self.cal.dialog_size[0])
            self.needs_anchor = (self.rect[0], self.rect[1], w, min(48, self.cal.dialog_size[1]))
        else:
            l, t, r, b = self.rect
            if not (l <= x <= r and t <= y <= b):
                return "That spot is outside the window corners you showed me. Hover inside the Save to Roblox window."
            spot = Spot(dx=x - self.origin[0], dy=y - self.origin[1], uia=_clean_uia(uia))
            if key.startswith("option:"):
                _, group, label = key.split(":", 2)
                self.cal.options[group][label] = spot
            else:
                self.cal.spots[key] = spot
        self.index += 1
        return None


def _clean_uia(uia):
    if not uia:
        return None
    out = {k: uia.get(k) for k in ("name", "control_type", "automation_id") if uia.get(k)}
    # A spot is only re-found by accessibility if it has a specific id or name.
    return out if (out.get("automation_id") or out.get("name")) else None
