"""A pretend Studio Save to Roblox window for testing the runner without Windows."""

import json

from uploadhelper.calibration import Calibration, Spot
from uploadhelper.runner import Dialog

ORIGIN = (100, 100)
RECT = (100, 100, 520, 720)

SPOTS = {
    "title": (60, 60),
    "description": (60, 130),
    "category_dropdown": (60, 210),
    "creator_dropdown": (60, 290),
    "submit": (330, 580),
}
OPTIONS = {"category": {"Hair": (60, 240)}, "creator": {"Secret Co": (60, 320)}}


def make_cal():
    cal = Calibration(dialog_size=(420, 620), window_title="Save to Roblox")
    cal.spots = {k: Spot(dx=v[0], dy=v[1]) for k, v in SPOTS.items()}
    cal.options = {g: {k: Spot(dx=v[0], dy=v[1]) for k, v in opts.items()} for g, opts in OPTIONS.items()}
    return cal


def queue_text(n=3):
    items = []
    for i, color in enumerate(["Black", "Brown", "Pink", "Blonde"][:n]):
        items.append({
            "title": f"Wolfcut Hair ({color})",
            "description": f"Wolfcut hair in {color} by Secret Co.\n\nhair, cute",
            "category": "Hair",
            "creator": "Secret Co",
            "groupId": 14116203,
            "price": 65,
            "style": "Wolfcut",
            "color": color,
        })
    return json.dumps({"format": "secretco-upload-queue", "version": 1, "group": {"name": "Secret Co", "id": 14116203}, "items": items})


class FakeDriver:
    def __init__(self, prefill="Wolfcut Hair (Black)"):
        self.open = True
        self.in_front = True
        self.titles = {"Roblox Studio - Place1"}
        self.texts = {"Save to Roblox", "Upload fee: 80 Robux"}  # the form itself mentions the fee
        self.fields = {"title": prefill, "description": "", "category": "", "creator": ""}
        self.focus = None
        self.clicks = []
        self.pasted = []
        self.stuck = set()  # fields that ignore pasted text
        self.on_submit = None  # callback(driver) when Submit is clicked
        self.on_click = None  # callback(driver, name)
        self.dropdown = None
        self.sleeps = 0.0
        self.escapes = 0
        self.control_points = {}  # uia name -> (x, y)

    # helpers
    def name_at(self, x, y):
        for k, (dx, dy) in SPOTS.items():
            if (ORIGIN[0] + dx, ORIGIN[1] + dy) == (x, y):
                return k
        for g, opts in OPTIONS.items():
            for label, (dx, dy) in opts.items():
                if (ORIGIN[0] + dx, ORIGIN[1] + dy) == (x, y):
                    return f"option:{g}:{label}"
        return f"({x},{y})"

    def clicked(self, name):
        return [c for c in self.clicks if c == name]

    # driver API
    def find_dialog(self, cal):
        return Dialog(origin=ORIGIN, rect=RECT, source="window") if self.open else None

    def studio_in_front(self):
        return self.in_front

    def window_titles(self):
        return set(self.titles)

    def dialog_texts(self, dialog):
        return set(self.texts) if self.open else set()

    def control_center(self, dialog, uia):
        return self.control_points.get(uia.get("name"))

    def click(self, x, y):
        name = self.name_at(x, y)
        self.clicks.append(name)
        if name in ("title", "description"):
            self.focus = name
        elif name == "category_dropdown":
            self.dropdown = "category"
        elif name == "creator_dropdown":
            self.dropdown = "creator"
        elif name.startswith("option:"):
            _, g, label = name.split(":", 2)
            if self.dropdown == g:
                self.fields[g] = label
            self.dropdown = None
        elif name == "submit" and self.on_submit:
            self.on_submit(self)
        if self.on_click:
            self.on_click(self, name)

    def select_all(self):
        pass

    def paste(self, text):
        self.pasted.append(text)
        if self.focus and self.focus not in self.stuck:
            self.fields[self.focus] = text

    def copy_selected(self):
        return self.fields.get(self.focus, "")

    def press_escape(self):
        self.escapes += 1

    def wait_modifiers_released(self):
        pass

    def sleep(self, s):
        self.sleeps += s
