"""Tests for Studio Control: the safety rules, the HTTP server and the studioctl client,
end to end, against a fake Windows driver. Run: python -m unittest discover -s tests -t ."""

import base64
import argparse
import contextlib
import io
import json
import os
import sys
import tempfile
import threading
import time
import unittest
import unittest.mock

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT)
sys.path.insert(0, os.path.join(ROOT, "client"))

import studioctl  # noqa: E402
import urllib.error  # noqa: E402
import urllib.request  # noqa: E402

from studiocontrol import bridge as bridge_mod  # noqa: E402
from studiocontrol import netconfig  # noqa: E402
from studiocontrol import policy as P  # noqa: E402
from studiocontrol.server import SAME_UPLOAD_SECONDS, Controller, Refused, serve  # noqa: E402

MAIN = 101
DIALOG = 202
OTHER = 999


class FakeDriver:
    def __init__(self):
        self.wins = [
            {"id": MAIN, "title": "Place1 - Roblox Studio", "rect": [0, 0, 2000, 1000], "foreground": True},
            {"id": DIALOG, "title": "Save to Roblox", "rect": [500, 200, 1100, 800], "foreground": False},
        ]
        self.front = True
        self.fg = MAIN
        self.popups = []
        self.actions = []
        self.elements = {}  # (x, y) -> chain
        self.other_on_top = set()  # screen points covered by a non-Studio window
        self.uia_lists = {}  # label -> [options]
        self.ocr_pages = None  # list of OCR results per scroll position, or None = no OCR
        self.window_els = []

    def studio_windows(self):
        return [dict(w, foreground=(w["id"] == self.fg)) for w in self.wins]

    def capture(self, window_id, rect, max_width, fmt="png"):
        self.actions.append(("capture", window_id, fmt))
        w = rect[2] - rect[0]
        scale = min(1.0, max_width / w)
        return (b"\x89PNG fake" if fmt == "png" else b"\xff\xd8JPEG fake"), scale

    # whole computer
    others = [{"id": 555, "title": "Discord", "rect": [0, 0, 800, 600], "foreground": False}]

    def all_windows(self):
        return self.studio_windows() + [dict(w) for w in self.others]

    def screen_rect(self):
        return [0, 0, 2560, 1440]

    # wait
    sig = b"a"

    def signature(self, window_id, rect):
        return self.sig

    # fill-item
    selected_row = [10, 100, 200, 120]
    menu = None
    controls = {}  # (kind, first label) -> {"rect", "name"}
    values = {}  # first label -> value read back

    def explorer_selected(self):
        return self.selected_row

    def find_menu_item(self, prefixes):
        return self.menu

    control_windows = None  # None = controls are in every window; else only in these window ids

    def find_control(self, window_id, kind, labels):
        if self.control_windows is not None and window_id not in self.control_windows:
            return None
        for lb in labels:
            if (kind, lb) in self.controls:
                return self.controls[(kind, lb)]
        return None

    def control_value(self, window_id, kind, labels):
        for lb in labels:
            if lb in self.values:
                return self.values[lb]
        return None

    def root_at(self, x, y):
        if (x, y) in self.other_on_top:
            return {"id": OTHER, "title": "Discord", "rect": [0, 0, 3000, 3000], "studio": False}
        for w in reversed(self.wins):
            if P.inside((x, y), w["rect"]):
                return {"id": w["id"], "title": w["title"], "rect": w["rect"], "studio": True}
        return None

    def element_chain(self, x, y):
        return self.elements.get((x, y), [("Studio canvas", "Pane")])

    def studio_in_front(self):
        return self.front

    def foreground_id(self):
        return self.fg

    def focus(self, wid):
        self.actions.append(("focus", wid))
        self.fg = wid
        return True

    def popup_texts(self):
        return [w["title"] for w in self.wins] + self.popups

    def window_elements(self, wid):
        return self.window_els

    def select_uia(self, wid, label, option):
        opts = self.uia_lists.get(label)
        if opts is None:
            return None
        hit = next((o for o in opts if o.lower() == option.lower()), None)
        if hit:
            self.actions.append(("select", label, hit))
            return {"chosen": hit}
        return None

    def ocr(self, rect):
        if self.ocr_pages is None:
            return None
        page = self.ocr_pages.pop(0) if len(self.ocr_pages) > 1 else self.ocr_pages[0]
        return page

    on_click = None

    def click(self, x, y, button, double):
        self.actions.append(("click", x, y, button, double))
        if self.on_click:
            self.on_click(x, y, button)

    def scroll(self, x, y, clicks):
        self.actions.append(("scroll", x, y, clicks))

    def paste(self, text):
        self.actions.append(("paste", text))

    def press(self, key):
        self.actions.append(("key", key))


def clicks(d):
    return [a for a in d.actions if a[0] == "click"]


def menu_opens(d):
    """Each way the Explorer menu was opened: a right-click or the keyboard's menu key."""
    return [a for a in d.actions if (a[0] == "click" and a[3] == "right") or a == ("key", "apps")]


class PolicyTests(unittest.TestCase):
    def setUp(self):
        self.p = P.Policy()

    def test_blocks_dangerous_buttons(self):
        for name in ("Submit", "Upload", "Buy for 750 Robux", "Purchase", "Confirm", "Publish to Roblox", "Pay", "Put on sale", "R$ 120", "OK", "Yes", "Save", "Delete", "Cut"):
            self.assertTrue(self.p.blocked_click([(name, "Button")]), name)

    def test_allows_normal_controls(self):
        for name in ("Title", "Description", "Hair", "Secret Co", "Creator", "Save to Roblox...", "Cancel", "Wolfcut Black"):
            self.assertIsNone(self.p.blocked_click([(name, "Edit")]), name)

    def test_whole_words_only(self):
        self.assertIsNone(self.p.blocked_click([("Payload test", "Text")]))
        self.assertIsNone(self.p.blocked_click([("Uploaded items", "Text")]))
        self.assertIsNone(self.p.blocked_click([("OK Hair Pack", "TreeItem")]))
        self.assertIsNone(self.p.blocked_click([("Save to Roblox...", "MenuItem")]))

    def test_label_inside_button_is_checked(self):
        chain = [("", "Text"), ("Submit", "Button"), ("Save to Roblox", "Window")]
        self.assertEqual(self.p.blocked_click(chain), "Submit")

    def test_window_title_is_not_checked(self):
        chain = [("Title", "Edit"), ("", "Group"), ("Upload Asset", "Window")]
        self.assertIsNone(self.p.blocked_click(chain))

    def test_keys(self):
        for k in ("tab", "Shift+Tab", "ESC", "ctrl+a", "f2", "ctrl+z"):
            self.assertTrue(P.key_allowed(k), k)
        for k in ("backspace", "delete", "del", "enter", "return", "space", "ctrl+enter", "alt+f4", "ctrl+v", "win+r", "ctrl+shift+esc", "ctrl+s"):
            self.assertFalse(P.key_allowed(k), k)

    def test_review_fixes(self):
        self.assertIsNone(self.p.blocked_click([("Buzz Cut Black", "TreeItem")]))  # an item's name, not the Cut command
        self.assertIsNone(self.p.blocked_click([("Sale Hair", "TreeItem")], "full"))
        self.assertTrue(self.p.blocked_click([("Cut", "MenuItem")]))
        self.assertTrue(self.p.blocked_click([("Create", "Button")]))  # can submit an upload
        self.assertTrue(self.p.spend_click([("Create", "Button")]))
        for k in ("backspace", "ctrl+shift+delete", "alt+delete", "ctrl+backspace"):
            self.assertFalse(self.p.key_allowed(k, "full"), k)
        self.assertTrue(self.p.blocked_click([("Buy now", "Button")], "full", studio=False))  # a browser
        self.assertTrue(self.p.blocked_click([("Pay", "Hyperlink")], "full", studio=False))
        self.assertIsNone(self.p.blocked_click([("Pay", "Button")], "full"))  # Studio's upload fee: allowed in Full Access

    def test_lock_words(self):
        self.assertTrue(self.p.lock_text(["Confirm Purchase", "x"]))
        self.assertTrue(self.p.lock_text(["Insufficient Robux"]))
        self.assertIsNone(self.p.lock_text(["Save to Roblox", "Upload fee: 750 Robux", "Description"]))

    def test_zone(self):
        zones = [{"title": "Save to Roblox", "dx": 400, "dy": 500, "w": 70, "h": 70}]
        self.assertTrue(P.in_zone((930, 720), "Save to Roblox", [500, 200, 1100, 800], zones))
        self.assertIsNone(P.in_zone((930, 720), "Other", [500, 200, 1100, 800], zones))
        self.assertIsNone(P.in_zone((600, 300), "Save to Roblox", [500, 200, 1100, 800], zones))


class NetTests(unittest.TestCase):
    def test_refuses_open_networks(self):
        self.assertIsNone(netconfig.resolve_host({"host": "0.0.0.0"})[0])

    def test_tailscale_detection(self):
        def no_cli(*a, **k):
            raise OSError
        self.assertEqual(netconfig.tailscale_ip(["192.168.1.5", "100.101.5.9"], run=no_cli), "100.101.5.9")
        self.assertIsNone(netconfig.tailscale_ip(["192.168.1.5"], run=no_cli))
        host, err = netconfig.resolve_host({"host": "tailscale"}, addresses=["10.0.0.2"], run=no_cli)
        self.assertIsNone(host)
        self.assertIn("Tailscale", err)

    def test_key_created_and_kept(self):
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "s.json")
            k1 = netconfig.load(p)["key"]
            self.assertGreaterEqual(len(k1), 32)
            self.assertEqual(netconfig.load(p)["key"], k1)


class ControllerTests(unittest.TestCase):
    def setUp(self):
        self.d = FakeDriver()
        self.t = [0.0]
        self.tmp = tempfile.TemporaryDirectory()
        self.events = []
        self.c = Controller(self.d, {"min_seconds_between_actions": 0.1}, state_dir=self.tmp.name, on_event=self.events.append, clock=self._clock)

    def tearDown(self):
        self.tmp.cleanup()

    def _clock(self):
        self.t[0] += 1.0
        return self.t[0]

    def test_needs_screenshot_first_and_scales(self):
        with self.assertRaises(Refused):
            self.c.click(MAIN, 10, 10)
        _, scale, _ = self.c.screenshot(MAIN, 1000)  # 2000 px wide -> half size
        self.assertEqual(scale, 0.5)
        self.c.click(MAIN, 100, 50)
        self.assertEqual(clicks(self.d)[-1], ("click", 200, 100, "left", False))

    def test_refuses_submit(self):
        self.c.screenshot(DIALOG, 1600)
        self.d.elements[(900, 750)] = [("Submit", "Button")]
        with self.assertRaises(Refused) as e:
            self.c.click(DIALOG, 400, 550)
        self.assertIn("never click", str(e.exception))
        self.assertEqual(clicks(self.d), [])

    def test_refuses_when_another_app_on_top(self):
        self.c.screenshot(MAIN, 4000)
        self.d.other_on_top.add((50, 60))
        with self.assertRaises(Refused):
            self.c.click(MAIN, 50, 60)

    def test_zone_blocks(self):
        self.c.screenshot(DIALOG, 1600)
        self.assertIn("added", self.c.add_zone(900, 750))
        with self.assertRaises(Refused) as e:
            self.c.click(DIALOG, 400, 550)
        self.assertIn("no-click zone", str(e.exception))
        # Zones survive a restart
        c2 = Controller(self.d, {}, state_dir=self.tmp.name)
        self.assertEqual(len(c2.zones), 1)

    def test_size_change_needs_new_shot(self):
        self.c.screenshot(DIALOG, 1600)
        self.d.wins[1]["rect"] = [500, 200, 1200, 800]
        with self.assertRaises(Refused):
            self.c.click(DIALOG, 10, 10)

    def test_payment_window_locks_everything(self):
        self.c.screenshot(MAIN, 4000)
        self.d.popups.append("Confirm Purchase")
        with self.assertRaises(Refused) as e:
            self.c.click(MAIN, 10, 10)
        self.assertEqual(e.exception.status, 423)
        self.d.popups.clear()
        with self.assertRaises(Refused):  # still locked until Noah resumes
            self.c.key("tab")
        self.c.set_paused(True)
        self.c.set_paused(False)
        self.c.key("tab")
        self.assertEqual(self.d.actions[-1], ("key", "tab"))

    def test_pause(self):
        self.c.set_paused(True)
        for fn in (lambda: self.c.key("tab"), lambda: self.c.type_text("x"), lambda: self.c.screenshot(MAIN)):
            with self.assertRaises(Refused):
                fn()

    def test_enter_and_space_never(self):
        for k in ("enter", "space", "return"):
            with self.assertRaises(Refused):
                self.c.key(k)
        self.assertEqual([a for a in self.d.actions if a[0] == "key"], [])

    def test_type_only_when_studio_in_front(self):
        self.d.front = False
        with self.assertRaises(Refused):
            self.c.type_text("hello")
        self.d.front = True
        self.c.type_text("Wolfcut Black\nSecond line")
        self.assertEqual(self.d.actions[-1], ("paste", "Wolfcut Black\nSecond line"))

    def test_rate_limit(self):
        c = Controller(self.d, {"min_seconds_between_actions": 0.5}, clock=lambda: 5.0)
        c.key("tab")
        with self.assertRaises(Refused) as e:
            c.key("tab")
        self.assertEqual(e.exception.status, 429)

    def test_list_and_done(self):
        with self.assertRaises(Refused):
            self.c.upload_list()
        with self.assertRaises(ValueError):
            self.c.load_list('{"format": "nope"}')
        n = self.c.load_list(json.dumps({"format": "secretco-upload-queue", "version": 1, "group": {"name": "Secret Co", "id": 14116203},
                                         "items": [{"title": "Wolfcut Black", "description": "d", "category": "Hair", "creator": "Secret Co", "price": 75}]}))
        self.assertEqual(n, 1)
        lst = self.c.upload_list()
        self.assertNotIn("price", lst["items"][0])
        self.c.mark_done("Wolfcut Black")
        self.assertTrue(self.c.upload_list()["items"][0]["done"])


class FullAccessPolicyTests(unittest.TestCase):
    def test_normal_allows_only_the_save_to_roblox_menu_item(self):
        p = P.Policy()
        self.assertIsNone(p.blocked_click([("Save to Roblox...", "MenuItem")]))
        self.assertIsNone(p.blocked_click([("Save to Roblox…", "MenuItem")]))
        self.assertTrue(p.blocked_click([("Save", "Button")]))
        self.assertTrue(p.blocked_click([("Publish to Roblox...", "MenuItem")]))

    def test_full_lifts_lists_but_keeps_hard_blocks(self):
        p = P.Policy()
        for ok in ("Submit", "Upload", "Confirm", "Pay 750 Robux", "OK", "Save", "Buy for 750 Robux"):
            self.assertIsNone(p.blocked_click([(ok, "Button")], "full"), ok)
        for bad in ("Set price", "Put on sale", "Sell item", "Buy Robux", "Get Premium", "Delete"):
            self.assertTrue(p.blocked_click([(bad, "Button")], "full"), bad)

    def test_hard_blocks_can_be_unticked(self):
        p = P.Policy(hard_blocks={"prices_and_sales": False, "delete": False})
        self.assertIsNone(p.blocked_click([("Set price", "Button")], "full"))
        self.assertIsNone(p.blocked_click([("Delete", "MenuItem")], "full"))
        self.assertTrue(p.blocked_click([("Buy Robux", "Button")], "full"))
        self.assertTrue(p.key_allowed("delete", "full"))

    def test_full_keys(self):
        p = P.Policy()
        for k in ("enter", "space", "ctrl+s", "a", "f5", "ctrl+shift+z"):
            self.assertTrue(p.key_allowed(k, "full"), k)
        for k in ("delete", "ctrl+x", "win+r", "win", "alt+f4", "alt+tab", "ctrl+alt+delete", "ctrl+shift+esc", "ctrl+esc"):
            self.assertFalse(p.key_allowed(k, "full"), k)

    def test_full_locks_only_on_real_money(self):
        p = P.Policy()
        self.assertIsNone(p.lock_text(["Confirm Purchase", "Upload fee: 750 Robux"], "full"))
        self.assertTrue(p.lock_text(["Buy Robux"], "full"))
        self.assertTrue(p.lock_text(["Add a payment method"], "full"))
        self.assertTrue(p.lock_text(["Insufficient Robux"], "full"))

    def test_robux_amount(self):
        self.assertEqual(P.robux_amount(["Upload for 750 Robux"]), 750)
        self.assertEqual(P.robux_amount(["Fee: R$ 1,250", "Robux 10"]), 1250)
        self.assertIsNone(P.robux_amount(["Save to Roblox"]))


class FullAccessTests(unittest.TestCase):
    def setUp(self):
        self.d = FakeDriver()
        self.t = [0.0]
        self.tmp = tempfile.TemporaryDirectory()
        self.events = []
        self.c = Controller(self.d, {"min_seconds_between_actions": 0}, state_dir=self.tmp.name,
                            on_event=self.events.append, clock=lambda: self.t[0], sleep=lambda s: None)
        self.d.elements[(900, 750)] = [("Submit", "Button")]
        self.d.elements[(700, 400)] = [("Confirm", "Button")]
        self.d.elements[(600, 300)] = [("Set price", "Button")]

    def tearDown(self):
        self.tmp.cleanup()

    def later(self, secs):
        self.t[0] += secs

    def test_needs_the_exact_phrase_and_starts_normal(self):
        self.assertEqual(self.c.mode, "normal")
        for typed in ("", "full access", "FULL", "yes"):
            with self.assertRaises(ValueError):
                self.c.enable_full(typed)
        self.assertEqual(self.c.mode, "normal")
        self.c.enable_full("FULL ACCESS")
        st = self.c.status()
        self.assertEqual(st["mode"], "full")
        self.assertEqual(st["full_access_time_left_s"], 3600)

    def test_submit_allowed_only_in_full(self):
        self.c.screenshot(DIALOG, 1600)
        with self.assertRaises(Refused):
            self.c.click(DIALOG, 400, 550)
        self.c.enable_full("FULL ACCESS", 15)
        r = self.c.click(DIALOG, 400, 550)
        self.assertEqual(r["spend"], "Submit")
        self.assertIn(("click", 900, 750, "left", False), clicks(self.d))
        with self.assertRaises(Refused) as e:  # hard block
            self.c.click(DIALOG, 100, 100)
        self.assertIn("hard blocks", str(e.exception))

    def test_time_limit_and_stop(self):
        self.c.enable_full("FULL ACCESS", 15)
        self.later(15 * 60 + 1)
        self.c.tick()
        self.assertEqual(self.c.mode, "normal")
        self.c.enable_full("FULL ACCESS", None)
        self.later(10 ** 6)
        self.c.tick()
        self.assertEqual(self.c.mode, "full")
        self.assertIsNone(self.c.time_left())
        self.c.stop()
        self.assertEqual(self.c.mode, "normal")
        self.assertTrue(self.c.paused)

    def test_upload_budget(self):
        self.c.screenshot(DIALOG, 1600)
        self.c.enable_full("FULL ACCESS", 60, max_uploads=1)
        self.c.click(DIALOG, 400, 550)  # Submit -> upload 1
        self.later(5)
        self.c.click(DIALOG, 200, 200)  # Confirm, same upload
        self.assertEqual(self.c.spent["uploads"], 1)
        self.later(SAME_UPLOAD_SECONDS + 1)
        with self.assertRaises(Refused):
            self.c.click(DIALOG, 400, 550)  # a second upload is over budget
        self.assertEqual(self.c.mode, "normal")
        self.assertTrue(any("budget" in e for e in self.events))
        self.assertEqual(len([a for a in clicks(self.d) if a[1:3] == (900, 750)]), 1)

    def test_quick_uploads_each_count(self):
        self.c.screenshot(DIALOG, 1600)
        self.c.enable_full("FULL ACCESS", 60, max_uploads=3, max_robux=10000)
        for _ in range(3):  # fee button + Pay & Submit, about 25 s per upload
            self.c.click(DIALOG, 400, 550)
            self.later(5)
            self.c.click(DIALOG, 200, 200)
            self.later(20)
        self.assertEqual(self.c.spent["uploads"], 3)
        with self.assertRaises(Refused):
            self.c.click(DIALOG, 400, 550)  # a 4th upload is over budget

    def test_budget_ends_full_after_the_last_upload_finishes(self):
        self.c.screenshot(DIALOG, 1600)
        self.c.enable_full("FULL ACCESS", 60, max_uploads=1)
        self.c.click(DIALOG, 400, 550)
        self.c.tick()
        self.assertEqual(self.c.mode, "full")  # still finishing that upload (Confirm may follow)
        self.later(SAME_UPLOAD_SECONDS + 1)
        self.c.tick()
        self.assertEqual(self.c.mode, "normal")

    def test_robux_budget_reads_the_fee(self):
        self.c.screenshot(DIALOG, 1600)
        self.c.enable_full("FULL ACCESS", 60, max_robux=1000)
        self.d.popups = ["Upload fee: 750 Robux"]
        self.c.click(DIALOG, 400, 550)
        self.assertEqual(self.c.spent["robux"], 750)
        self.later(SAME_UPLOAD_SECONDS + 1)
        with self.assertRaises(Refused):
            self.c.click(DIALOG, 400, 550)
        self.assertEqual(self.c.mode, "normal")

    def test_assumed_fee_replaced_by_real_fee(self):
        self.c.screenshot(DIALOG, 1600)
        self.c.enable_full("FULL ACCESS", 60, max_robux=5000)
        self.c.click(DIALOG, 400, 550)  # fee not visible yet
        self.assertEqual(self.c.spent["robux"], 750)
        self.d.popups = ["Pay 300 Robux?"]
        self.later(3)
        self.c.click(DIALOG, 200, 200)
        self.assertEqual(self.c.spent, {"uploads": 1, "robux": 300})

    def test_enter_counts_as_spend_when_window_offers_submit(self):
        self.c.enable_full("FULL ACCESS", 60, max_uploads=1)
        self.d.window_els = [{"type": "Button", "name": "Submit", "rect": [0, 0, 1, 1]}]
        r = self.c.key("enter", DIALOG)
        self.assertTrue(r["spend"])
        self.later(SAME_UPLOAD_SECONDS + 1)
        with self.assertRaises(Refused):
            self.c.key("enter", DIALOG)

    def test_real_money_window_locks_and_ends_full(self):
        self.c.screenshot(DIALOG, 1600)
        self.c.enable_full("FULL ACCESS", 60)
        self.d.popups = ["Buy Robux"]
        with self.assertRaises(Refused):
            self.c.click(DIALOG, 400, 550)
        self.assertEqual(self.c.mode, "normal")
        self.assertTrue(self.c.locked)

    def test_full_access_log(self):
        self.c.screenshot(DIALOG, 1600)
        self.c.enable_full("FULL ACCESS", 60)
        self.c.click(DIALOG, 400, 550)
        self.c.end_full()
        with open(os.path.join(self.tmp.name, "full_access_log.jsonl"), encoding="utf-8") as f:
            lines = [json.loads(x) for x in f]
        self.assertEqual([x.get("event") or x.get("action") for x in lines], ["full_access_on", "click", "full_access_off"])
        click = lines[1]
        self.assertEqual(click["clicked"], "Submit")
        self.assertEqual(click["window"], "Save to Roblox")
        self.assertTrue(os.path.exists(os.path.join(self.tmp.name, click["thumbnail"])))

    def test_restart_is_normal(self):
        self.c.enable_full("FULL ACCESS", None)
        c2 = Controller(self.d, {}, state_dir=self.tmp.name)
        self.assertEqual(c2.mode, "normal")


class SpeedTests(unittest.TestCase):
    def setUp(self):
        self.d = FakeDriver()
        self.slept = []
        self.c = Controller(self.d, {"min_seconds_between_actions": 0.2}, clock=lambda: 1.0, sleep=self.slept.append)

    def fresh(self):
        self.c = Controller(self.d, {"min_seconds_between_actions": 0}, sleep=self.slept.append)

    def test_brings_window_to_front_before_click(self):
        self.c.screenshot(DIALOG, 1600)
        self.c.click(DIALOG, 10, 10)
        i_focus = self.d.actions.index(("focus", DIALOG))
        i_click = self.d.actions.index(("click", 510, 210, "left", False))
        self.assertLess(i_focus, i_click)
        self.assertIn(("capture", DIALOG, "jpeg"), self.d.actions)  # window capture, not the screen

    def test_batch_runs_steps_and_returns_one_screenshot(self):
        self.c.screenshot(DIALOG, 1600)
        self.d.elements[(600, 260)] = [("Title", "Edit")]
        r = self.c.batch([
            {"action": "click", "window": DIALOG, "x": 100, "y": 60},
            {"action": "key", "key": "ctrl+a"},
            {"action": "type", "text": "Wolfcut Black"},
            {"action": "wait", "seconds": 0.5},
        ], {"window": DIALOG})
        self.assertTrue(r["ok"])
        self.assertEqual([x["action"] for x in r["results"]], ["click", "key", "type", "wait"])
        self.assertEqual(r["screenshot"]["window"], DIALOG)
        self.assertTrue(base64.b64decode(r["screenshot"]["jpeg_base64"]).startswith(b"\xff\xd8"))  # small JPEG by default
        self.assertIn(0.5, self.slept)
        self.assertTrue(any(0 < x < 0.21 for x in self.slept))  # waited instead of refusing "too fast"

    def test_batch_stops_at_first_refusal(self):
        self.c.screenshot(DIALOG, 1600)
        r = self.c.batch([
            {"action": "type", "text": "a", "window": DIALOG},
            {"action": "key", "key": "enter"},
            {"action": "type", "text": "never typed"},
        ])
        self.assertFalse(r["ok"])
        self.assertEqual(r["stopped_at_step"], 2)
        self.assertEqual(len(r["results"]), 2)
        self.assertNotIn(("paste", "never typed"), self.d.actions)
        self.assertIn("screenshot", r)

    def test_batch_rejects_unknown_and_too_many(self):
        r = self.c.batch([{"action": "launch_rocket"}])
        self.assertEqual(r["stopped_at_step"], 1)
        with self.assertRaises(Refused):
            self.c.batch([{"action": "wait"}] * 61)

    def test_select_by_ui_automation(self):
        self.d.uia_lists["Creator"] = ["Noah", "Secret Co", "Other Group"]
        r = self.c.select(DIALOG, "Creator", "secret co")
        self.assertEqual((r["chosen"], r["method"]), ("Secret Co", "uia"))

    def test_select_ocr_fallback_scrolls_until_found(self):
        self.c.screenshot(DIALOG, 1600)
        self.d.ocr_pages = [[("Noah", (520, 400, 580, 420))], [("Secret Co", (520, 500, 600, 520))]]
        r = self.c.select(DIALOG, "Creator", "Secret Co", at=[100, 100])
        self.assertEqual((r["chosen"], r["method"]), ("Secret Co", "ocr"))
        self.assertTrue(any(a[0] == "scroll" for a in self.d.actions))
        self.assertEqual(clicks(self.d)[-1], ("click", 560, 510, "left", False))

    def test_select_without_ocr_or_position(self):
        self.fresh()
        with self.assertRaises(Refused) as e:
            self.c.select(DIALOG, "Creator", "Secret Co")
        self.assertIn("at", str(e.exception))
        self.c.screenshot(DIALOG, 1600)
        with self.assertRaises(Refused) as e:
            self.c.select(DIALOG, "Creator", "Secret Co", at=[100, 100])
        self.assertIn("OCR", str(e.exception))
        self.assertNotIn(("key", "escape"), self.d.actions)  # never Escape: Roblox's forms ask to discard
        self.assertEqual([a for a in self.d.actions if a[0] == "click"], [("click", 600, 300, "left", False)] * 2)

    def test_select_blocked_option(self):
        self.d.uia_lists["Status"] = ["On sale"]
        with self.assertRaises(Refused):
            self.c.select(DIALOG, "Status", "On sale")

    def test_text_gives_click_positions_in_screenshot_pixels(self):
        self.d.window_els = [
            {"type": "Text", "name": "Title", "rect": [520, 220, 580, 240]},
            {"type": "Edit", "name": "", "value": "Wolfcut Black", "rect": [600, 220, 1000, 240]},
            {"type": "Text", "name": "Error: instances are not part of the approved schema", "rect": [0, 0, 0, 0]},
        ]
        self.c.screenshot(MAIN, 1000)  # MAIN is 2000 wide -> scale 0.5
        r = self.c.window_text(DIALOG)
        self.assertEqual(r["elements"][0]["x"], 50)  # scale 1 (no shot of the dialog yet)
        self.c.screenshot(DIALOG, 300)  # 600 wide -> min 320 -> scale 0.5333
        r = self.c.window_text(DIALOG)
        self.assertEqual(r["elements"][1]["value"], "Wolfcut Black")
        self.assertNotIn("x", r["elements"][2])
        self.assertAlmostEqual(r["elements"][0]["x"], round(50 * 320 / 600))


class KeyTargetTests(unittest.TestCase):
    def test_key_after_the_shot_window_closed_goes_to_studio(self):
        d = FakeDriver()
        c = Controller(d, {"min_seconds_between_actions": 0}, sleep=lambda s: None)
        menu = {"id": 4242, "title": "RobloxStudio", "rect": [0, 0, 229, 366]}
        d.wins = d.wins + [menu]
        c.screenshot(4242)
        d.wins = [w for w in d.wins if w["id"] != 4242]  # the menu closed
        c.key("escape")  # no "That isn't an open Roblox Studio window"
        self.assertIn(("key", "escape"), d.actions)


class WholeComputerTests(unittest.TestCase):
    def setUp(self):
        self.d = FakeDriver()
        self.c = Controller(self.d, {"min_seconds_between_actions": 0}, sleep=lambda s: None)

    def test_only_studio_unless_whole_computer(self):
        self.assertNotIn(555, [w["id"] for w in self.c.windows()])
        with self.assertRaises(Refused):
            self.c.screenshot(555)
        self.c.enable_full("FULL ACCESS", 60)  # Studio-only Full Access
        self.assertNotIn(555, [w["id"] for w in self.c.windows()])
        self.c.end_full()
        self.c.enable_full("FULL ACCESS", 60, whole_computer=True)
        ids = [w["id"] for w in self.c.windows()]
        self.assertIn(555, ids)
        self.assertIn(0, ids)  # the whole screen
        self.assertTrue(self.c.status()["whole_computer"])

    def test_whole_computer_clicks_and_keys_anywhere(self):
        self.c.enable_full("FULL ACCESS", 60, whole_computer=True)
        self.c.screenshot(0, 2560)  # full size, so screenshot pixels = screen pixels
        self.d.other_on_top.add((50, 60))
        self.c.click(0, 50, 60)  # a non-Studio app: allowed now
        self.assertIn(("click", 50, 60, "left", False), clicks(self.d))
        self.c.screenshot(555)
        self.c.click(555, 10, 10)
        self.assertEqual(self.d.fg, 555)  # brought Discord to the front first
        for k in ("alt+tab", "win", "win+r", "enter"):
            self.c.key(k, 555)
        self.d.front = False  # typing into a non-Studio window is fine in whole-computer mode
        self.c.type_text("hello", 555)

    def test_never_studio_controls_own_window(self):
        own = {"id": 777, "title": "Secret Co Studio Control", "rect": [1000, 0, 1400, 500], "foreground": False, "own": True}
        self.d.others = self.d.others + [own]
        self.c.enable_full("FULL ACCESS", 60, whole_computer=True)
        self.assertNotIn(777, [w["id"] for w in self.c.windows()])
        with self.assertRaises(Refused):
            self.c.screenshot(777)
        self.c.screenshot(0, 2560)
        orig = self.d.root_at
        self.d.root_at = lambda x, y: dict(own) if x >= 1000 else orig(x, y)
        with self.assertRaises(Refused):
            self.c.click(0, 1100, 100)  # clicking it through the whole-screen view
        self.d.fg = 777
        with self.assertRaises(Refused):
            self.c.type_text("FULL ACCESS", 0)
        with self.assertRaises(Refused):
            self.c.key("enter", 0)

    def test_hard_blocks_still_apply_on_the_whole_computer(self):
        self.c.enable_full("FULL ACCESS", 60, whole_computer=True)
        self.c.screenshot(555)
        self.d.elements[(20, 20)] = [("Buy Robux", "Button")]
        with self.assertRaises(Refused):
            self.c.click(555, 20, 20)
        with self.assertRaises(Refused):
            self.c.key("delete", 555)

    def test_studio_only_full_access_keeps_windows_keys_blocked(self):
        self.c.enable_full("FULL ACCESS", 60)
        for k in ("alt+tab", "win+r"):
            with self.assertRaises(Refused):
                self.c.key(k)

    def test_ending_full_access_ends_whole_computer(self):
        self.c.enable_full("FULL ACCESS", 60, whole_computer=True)
        self.c.stop()
        self.c.set_paused(False)
        self.assertFalse(self.c.whole)
        self.assertNotIn(555, [w["id"] for w in self.c.windows()])


class PluginBridge:
    """Answers bridge commands the way the plugin's AI helper mode would."""

    selected = False  # False = don't track selection (older tests)
    on_open_save = None  # set to make open_save "open" the upload window

    def __init__(self, bridge, items, log):
        self.b, self.log = bridge, log
        self.b.sync({"items": items, "selected": None})

    def answer(self, timeout):
        out = self.b.sync({"items": self.b.items, "selected": self.b.selected})
        for cmd in out["commands"]:
            self.log.append((cmd["op"], cmd["title"]))
            it = self.b.find(cmd.get("item") or cmd["title"])
            ok = it is not None and (cmd["op"] != "prep" or it.get("status") == "Ready")
            if cmd["op"] in ("select", "prep") and ok:
                self.selected = it.get("id")
            if cmd["op"] == "deselect" and self.selected is not False:
                self.selected = None
            if cmd["op"] == "is_selected" and self.selected is not False:
                ok = ok and self.selected == it.get("id")
            msg = "ready" if ok else "needs fix"
            if cmd["op"] == "open_save":  # an older plugin (or tests that don't set it) can't
                ok = ok and self.on_open_save is not None
                if ok:
                    self.selected = it.get("id")
                    self.on_open_save()
            if ok and cmd["op"] == "mark_uploaded":
                it["uploaded"] = True
            self.b.result({"id": cmd["id"], "ok": ok, "message": msg, "item": it})


ITEM = {"title": "Wolfcut Hair (Black)", "description": "Black wolfcut.\nSecond line", "category": "Hair",
        "creator": "Secret Co", "status": "Ready", "problems": []}


class UnreadableSpotTests(unittest.TestCase):
    def setUp(self):
        self.d = FakeDriver()
        self.c = Controller(self.d, {"min_seconds_between_actions": 0}, sleep=lambda s: None)
        self.c.screenshot(DIALOG)

    def test_nameless_spot_refused_without_ocr(self):
        self.d.elements[(600, 400)] = [("", "Pane")]
        with self.assertRaises(Refused):
            self.c.click(DIALOG, 100, 200)

    def test_nameless_submit_read_by_ocr_is_refused(self):
        self.d.elements[(600, 400)] = [("", "Pane")]
        self.d.ocr_pages = [[("Submit", (560, 390, 640, 410))]]
        with self.assertRaises(Refused) as e:
            self.c.click(DIALOG, 100, 200)
        self.assertIn("Submit", str(e.exception))

    def test_nameless_text_box_read_by_ocr_is_fine(self):
        self.d.elements[(600, 400)] = [("", "Pane")]
        self.d.ocr_pages = [[("Title", (500, 390, 540, 410))]]
        self.assertTrue(self.c.click(DIALOG, 100, 200)["ok"])

    def test_budget_window_does_not_slide(self):
        clock = [0.0]
        c = Controller(self.d, {"min_seconds_between_actions": 0}, clock=lambda: clock[0], sleep=lambda s: None)
        c.enable_full("FULL ACCESS", None, max_uploads=1)
        c.screenshot(DIALOG)
        self.d.elements[(600, 400)] = [("Submit", "Button")]
        c.click(DIALOG, 100, 200)
        for _ in range(3):  # more "Submit" clicks 80 s apart used to count as the same upload forever
            clock[0] += 80
            try:
                c.click(DIALOG, 100, 200)
            except Refused:
                break
        self.assertEqual(c.mode, "normal")

    def test_scroll_over_dropdown_refused(self):
        self.d.elements[(600, 400)] = [("Creator", "ComboBox")]
        with self.assertRaises(Refused):
            self.c.scroll(DIALOG, 100, 200, -3)


class FillItemTests(unittest.TestCase):
    def setUp(self):
        self.d = FakeDriver()
        self.tmp = tempfile.TemporaryDirectory()
        self.c = Controller(self.d, {"min_seconds_between_actions": 0}, state_dir=self.tmp.name, sleep=lambda s: None)
        self.b = bridge_mod.Bridge()
        self.c.bridge = self.b
        self.plugin_log = []
        self.plugin = PluginBridge(self.b, [dict(ITEM)], self.plugin_log)
        self.b_wait = lambda t: self.plugin.answer(t)
        orig = self.b.command
        self.b.command = lambda op, title, timeout=8.0, wait=None, item=None: orig(op, title, timeout, wait=self.b_wait, item=item)
        # Studio: dialog closed at first; the right-click menu has "Save to Roblox..."
        self.d.wins = [w for w in self.d.wins if w["id"] != DIALOG]
        self.d.menu = [30, 130, 180, 150]
        self.d.elements[(105, 140)] = [("Save to Roblox...", "MenuItem")]
        self.d.controls = {("edit", "Title"): {"rect": [600, 250, 1000, 270], "name": "Title"},
                           ("edit", "Description"): {"rect": [600, 300, 1000, 400], "name": "Description"},
                           ("button", "Submit"): {"rect": [900, 740, 1000, 770], "name": "Submit"}}
        self.d.elements[(950, 755)] = [("Submit", "Button")]
        self.d.uia_lists = {"Content Type": ["Model", "Avatar Item"], "Asset Type": ["Hat Accessory", "Hair Accessory"], "Creator": ["Noah", "Secret Co"]}
        self.d.values = {"Title": ITEM["title"], "Description": ITEM["description"]}
        self.d.control_windows = {DIALOG, 303}  # like Studio: the form's boxes are only in the dialog

        def on_click(x, y, button):
            if (x, y) == (105, 140):  # menu item -> dialog opens
                self.d.wins.append({"id": DIALOG, "title": "Save to Roblox", "rect": [500, 200, 1100, 800]})
        self.d.on_click = on_click

    def tearDown(self):
        self.tmp.cleanup()

    def test_fills_everything_and_stops_before_submit(self):
        r = self.c.fill_item(ITEM["title"])
        self.assertTrue(r["ok"], r)
        self.assertEqual(r["stage"], "filled")
        self.assertIn(("prep", ITEM["title"]), self.plugin_log)
        # no plugin here, so the row is already selected: the menu key opens its menu (a right-click on
        # a selected row would start renaming it)
        self.assertIn(("key", "apps"), self.d.actions)
        self.assertNotIn("right", [c[3] for c in clicks(self.d)])
        pastes = [a[1] for a in self.d.actions if a[0] == "paste"]
        self.assertEqual(pastes, [ITEM["title"], ITEM["description"]])
        chosen = [a[1:] for a in self.d.actions if a[0] == "select"]
        self.assertEqual(chosen, [("Content Type", "Avatar Item"), ("Asset Type", "Hair Accessory"), ("Creator", "Secret Co")])
        order = [a[0] for a in self.d.actions if a[0] in ("select", "paste")]
        self.assertEqual(order, ["select", "select", "paste", "paste", "select"])  # Roblox's order: type, then title
        self.assertNotIn(("click", 950, 755, "left", False), clicks(self.d))  # never Submit in Normal mode

    def test_stops_on_plugin_problems(self):
        self.b.items[0]["status"] = "Needs fix"
        r = self.c.fill_item(ITEM["title"])
        self.assertFalse(r["ok"])
        self.assertEqual(r["stage"], "prep")
        self.assertEqual(clicks(self.d), [])

    def test_stops_when_a_box_doesnt_take_the_text(self):
        self.d.values["Title"] = "Something else"
        r = self.c.fill_item(ITEM["title"])
        self.assertFalse(r["ok"])
        self.assertIn("Title box shows", r["message"])

    def test_stops_when_a_choice_is_missing(self):
        self.d.uia_lists["Creator"] = ["Noah"]
        r = self.c.fill_item(ITEM["title"])
        self.assertFalse(r["ok"])
        self.assertIn("studioctl select", r["message"])

    def test_reports_errors_shown_in_the_window(self):
        self.d.window_els = [{"type": "Text", "name": "The following instances are not part of the approved schema"}]
        r = self.c.fill_item(ITEM["title"])
        self.assertFalse(r["ok"])
        self.assertTrue(r["texts"])

    def test_submit_needs_full_access(self):
        r = self.c.fill_item(ITEM["title"], submit=True)
        self.assertFalse(r["ok"])
        self.assertIn("Full Access", r["message"])
        self.assertEqual(clicks(self.d), [])

    def test_full_access_uploads_and_marks_uploaded(self):
        self.c.enable_full("FULL ACCESS", 60, max_uploads=5)
        state = {}

        def on_click(x, y, button):
            if (x, y) == (105, 140):
                self.d.wins.append({"id": DIALOG, "title": "Save to Roblox", "rect": [500, 200, 1100, 800]})
            elif (x, y) == (950, 755):  # Submit -> fee confirmation
                self.d.wins.append({"id": 303, "title": "Confirm", "rect": [600, 300, 900, 500]})
                self.d.controls[("button", "Confirm")] = {"rect": [700, 450, 800, 480], "name": "Confirm"}
                self.d.elements[(750, 465)] = [("Confirm", "Button")]
                self.d.popups = ["Upload for 750 Robux"]
            elif (x, y) == (750, 465):  # Confirm -> success message, then the windows close
                self.d.wins = [w for w in self.d.wins if w["id"] not in (DIALOG, 303)]
                self.d.wins.append({"id": 404, "title": "Upload successful", "rect": [600, 300, 900, 500]})
                self.d.popups = []
                state["confirmed"] = True
        self.d.on_click = on_click
        r = self.c.fill_item(ITEM["title"], submit=True)
        self.assertTrue(r["ok"], r)
        self.assertEqual(r["stage"], "uploaded")
        self.assertTrue(state.get("confirmed"))
        self.assertEqual(self.c.spent, {"uploads": 1, "robux": 750})
        self.assertIn(("mark_uploaded", ITEM["title"]), self.plugin_log)
        self.assertIn(ITEM["title"].lower(), self.c.done)

    def test_closed_without_success_is_not_marked_uploaded(self):
        self.c.enable_full("FULL ACCESS", 60, max_uploads=5)

        def on_click(x, y, button):
            if (x, y) == (105, 140):
                self.d.wins.append({"id": DIALOG, "title": "Save to Roblox", "rect": [500, 200, 1100, 800]})
            elif (x, y) == (950, 755):  # Submit -> window just closes (cancelled? crashed?)
                self.d.wins = [w for w in self.d.wins if w["id"] != DIALOG]
        self.d.on_click = on_click
        r = self.c.fill_item(ITEM["title"], submit=True)
        self.assertEqual(r["stage"], "submitted_unconfirmed")
        self.assertNotIn(("mark_uploaded", ITEM["title"]), self.plugin_log)
        self.assertNotIn(ITEM["title"].lower(), self.c.done)

    def test_unreadable_form_without_its_labels_returns_screen_text(self):
        self.d.control_windows = set()  # Windows sees no boxes in the dialog
        self.d.ocr_pages = [[("Title", (520, 260, 560, 280)), ("Submit", (900, 740, 1000, 770))]]
        r = self.c.fill_item(ITEM["title"])
        self.assertFalse(r["ok"])
        self.assertEqual(r["detail"], "no_box")
        self.assertEqual(r["ocr"][0], {"text": "Title", "x": 40, "y": 70})
        self.assertEqual([a for a in self.d.actions if a[0] == "paste"], [])

    # --- Claude Code's 5th report: "Asset Configuration" is drawn by Studio; fill it off the screen

    VISIBLE = 8  # rows the open list shows (the 1672x1100 upload window)

    def _asset_config(self):
        d = self.d
        d.control_windows = set()
        d.window_els = []
        # Roblox's real lists (as read on Noah's PC); Secret Co is in the middle, after look-alikes
        cats = ["Body", "Head", "Shoes", "Avatar Animations", "Back Accessory", "Dress Skirt Accessory", "Eye Makeup",
                "Face Accessory", "Face Makeup", "Front Accessory", "Hair", "Hat", "Jacket Accessory", "Lip Makeup",
                "Neck Accessory", "Pants Accessory", "Shirt Accessory", "Shorts Accessory", "Shoulder Accessory",
                "Sweater Accessory", "T-Shirt Accessory", "Waist Accessory"]
        creators = ["Me", "Secret UGC Official", "Saturn Creation's", "Secret UGC Private Uploads", "Secret Enterprise",
                    "Secret Corp", "Empirical UGC", "PDS | Private Development Studio", "Secret Co", "LIMTD.",
                    "Train Wreck Studios", "VX Designs LLC"]
        self.mouse = (0, 0)
        f = self.form = {"title": "Vx Test Hair (Original)", "desc": "", "content": "Development Item",
                         "cat": "Choose one", "creator": "Me", "open": None, "off": 0, "focus": None, "validated": False}

        self.popup_ocr = {}

        def lines(rect):
            if tuple(rect) in self.popup_ocr:
                return self.popup_ocr[tuple(rect)]
            if rect != [500, 200, 1100, 800] or not any(w["id"] == DIALOG for w in d.wins):
                return []
            out = [("Title", (520, 230, 560, 250)), (f["title"], (700, 230, 900, 250)),
                   ("Description", (520, 280, 620, 300)),
                   ("Content Type", (520, 330, 640, 350)), ("Development Item", (700, 330, 820, 350)),
                   ("Avatar Item", (850, 330, 950, 350)),
                   ("Asset Category", (520, 380, 650, 400)), (f["cat"], (700, 380, 820, 400)),
                   ("80", (880, 760, 910, 780)), ("Cancel", (960, 760, 1020, 780))]
            if f["desc"]:
                out.append((f["desc"].splitlines()[0], (700, 280, 950, 300)))
            if f["validated"]:
                out.append(("Validation Succeeded", (850, 380, 1000, 400)))
            if f["cat"] != "Choose one":
                out += [("Creator", (520, 430, 600, 450)), (f["creator"], (700, 430, 820, 450))]
            if f["open"]:
                opts = (cats if f["content"] == "Avatar Item" else ["Model", "Decal"]) if f["open"] == "cat" else creators
                base = 412 if f["open"] == "cat" else 462
                for i, o in enumerate(opts[f["off"]:f["off"] + self.VISIBLE]):
                    rc = (700, base + 22 * i, 820, base + 22 * i + 16)
                    mx, my = self.mouse
                    if rc[0] <= mx <= rc[2] and rc[1] - 3 <= my <= rc[3] + 3:  # highlighted under the mouse
                        o = {"Hair": "nau", "Secret Co": "Secret Ca"}.get(o, o.lower()[::-1])
                    out.append((o, rc))
            return out
        d.ocr = lines

        def on_click(x, y, button):
            self.mouse = (x, y)
            if (x, y) == (105, 140):
                d.wins.append({"id": DIALOG, "title": "Asset Configuration", "rect": [500, 200, 1100, 800]})
                return
            if self.on_form_click and self.on_form_click(x, y):
                return
            if f["open"]:
                # the real option under the mouse (whatever OCR makes of it)
                opts = (cats if f["content"] == "Avatar Item" else ["Model", "Decal"]) if f["open"] == "cat" else creators
                base = 412 if f["open"] == "cat" else 462
                for i, o in enumerate(opts[f["off"]:f["off"] + self.VISIBLE]):
                    rc = (700, base + 22 * i, 820, base + 22 * i + 16)
                    if (x, y) == ((rc[0] + rc[2]) // 2, (rc[1] + rc[3]) // 2):
                        if f["open"] == "cat":
                            f["cat"], f["validated"] = o, (o == "Hair")
                        else:
                            f["creator"] = o
                f["open"], f["off"] = None, 0
                return
            if (x, y) == (900, 340):
                f["content"], f["cat"] = "Avatar Item", "Choose one"
            elif (x, y) == (760, 390):
                f["open"] = "cat"
            elif (x, y) == (760, 440):
                f["open"] = "creator"
            elif y == 240:
                f["focus"] = "title"
            elif y == 290:
                f["focus"] = "desc"
        d.on_click = on_click

        def scroll(x, y, clicks):
            self.mouse = (x, y)
            d.actions.append(("scroll", x, y, clicks))
            n = len(cats) if f["open"] == "cat" else len(creators)
            f["off"] = max(0, min(n - self.VISIBLE, f["off"] - clicks * 3))  # Windows: 3 rows per wheel notch
        d.scroll = scroll

        def move(x, y):
            self.mouse = (x, y)
        d.move = move

        def paste(text):
            d.actions.append(("paste", text))
            if f["focus"] == "title":
                f["title"] = text
            elif f["focus"] == "desc":
                f["desc"] = text
        d.paste = paste
        self.b.items[0]["title"] = "Vx Test Hair (Original)"
        self.on_form_click = None
        return f

    def _with_pay_question(self, charged=80):
        d = self.d
        ASK = {"id": 950, "title": "RobloxStudio", "rect": [600, 400, 966, 573]}
        self.paid = False
        self.popup_ocr[(600, 400, 966, 573)] = [
            ("Are you sure you want to submit \"Vx Test Hair (Original)\"?", (610, 420, 950, 436)),
            (f"Your Roblox account will be charged {charged}.", (610, 440, 900, 456)),
            ("Pay & Submit", (810, 534, 875, 550)), ("Cancel", (890, 534, 940, 550))]

        def on_form_click(x, y):
            if (x, y) == (895, 770):
                d.wins.append(dict(ASK))
                return True
            if (x, y) == (842, 542):  # Pay & Submit
                self.paid = True
                d.wins = [w for w in d.wins if w["id"] not in (950, DIALOG)]
                d.wins.append({"id": 951, "title": "RobloxStudio", "rect": [600, 400, 900, 500]})
                self.popup_ocr[(600, 400, 900, 500)] = [("Your item was submitted successfully", (610, 420, 890, 436))]
                return True
            if (x, y) == (915, 542):  # Cancel
                d.wins = [w for w in d.wins if w["id"] != 950]
                return True
            return False
        self.on_form_click = on_form_click

    def test_asset_configuration_filled_off_the_screen(self):
        f = self._asset_config()
        r = self.c.fill_item("Vx Test Hair (Original)")
        self.assertTrue(r["ok"], r)
        self.assertEqual((f["content"], f["cat"], f["creator"]), ("Avatar Item", "Hair", "Secret Co"))
        self.assertEqual(f["desc"], ITEM["description"])
        self.assertEqual(f["title"], "Vx Test Hair (Original)")  # already right: not retyped
        self.assertNotIn(("paste", "Vx Test Hair (Original)"), self.d.actions)
        self.assertTrue(any(a[0] == "scroll" for a in self.d.actions))  # Hair and Secret Co needed scrolling
        self.assertTrue(any("Validation Succeeded" in st for st in r["steps"]), r["steps"])
        fee = [c for c in clicks(self.d) if c[2] >= 760]
        self.assertEqual(fee, [])  # never the Robux button (or Cancel)
        self.assertIn("click the Robux button yourself", r["message"])
        self.assertNotIn(("key", "escape"), self.d.actions)
        self.assertEqual([(x["field"], x["ok"]) for x in r["fields"]],
                         [("Content Type", True), ("Asset Type", True), ("Title", True), ("Description", True), ("Creator", True)])

    def test_look_alike_groups_are_never_chosen(self):
        f = self._asset_config()
        self.c.fill_recipe = None
        orig = self.b.items[0]
        orig["creator"] = "Secret Co"
        # "Secret Co" isn't in this account's list: only look-alikes
        r_lines = self.d.ocr

        def no_secret_co(rect):
            return [(t, rc) for t, rc in r_lines(rect) if t != "Secret Co"]
        self.d.ocr = no_secret_co
        r = self.c.fill_item("Vx Test Hair (Original)")
        self.assertFalse(r["ok"])
        self.assertEqual(r["detail"], "no_option")
        self.assertEqual(f["creator"], "Me")  # nothing else was picked

    def test_screen_form_submit_needs_a_budget(self):
        self._asset_config()
        self._with_pay_question()
        self.c.enable_full("FULL ACCESS", 60)  # no budget
        r = self.c.fill_item("Vx Test Hair (Original)", submit=True)
        self.assertFalse(r["ok"])
        self.assertEqual(r["detail"], "no_budget")
        self.assertEqual([c for c in clicks(self.d) if c[2] >= 760], [])

    def test_screen_form_submit_in_normal_mode_is_refused(self):
        self._asset_config()
        r = self.c.fill_item("Vx Test Hair (Original)", submit=True)
        self.assertFalse(r["ok"])
        self.assertEqual(r["stage"], "submit")
        self.assertIn("Full Access", r["message"])
        self.assertEqual([c for c in clicks(self.d) if c[2] >= 760], [])

    def test_screen_form_full_access_pays_and_marks_uploaded(self):
        self._asset_config()
        self._with_pay_question()
        self.c.enable_full("FULL ACCESS", 60, max_uploads=3)
        r = self.c.fill_item("Vx Test Hair (Original)", submit=True)
        self.assertTrue(r["ok"], r)
        self.assertEqual(r["stage"], "uploaded")
        self.assertTrue(self.paid)
        self.assertEqual(self.c.spent, {"uploads": 1, "robux": 80})  # the fee read off the screen
        self.assertIn(("mark_uploaded", "Vx Test Hair (Original)"), self.plugin_log)

    def test_screen_form_stop_at_confirm(self):
        self._asset_config()
        self._with_pay_question()
        self.c.enable_full("FULL ACCESS", 60, max_uploads=3)
        r = self.c.fill_item("Vx Test Hair (Original)", submit=True, stop_at_confirm=True)
        self.assertTrue(r["ok"], r)
        self.assertEqual(r["stage"], "confirm_open")
        self.assertFalse(self.paid)
        self.assertIn("charged 80", r["message"])

    def test_screen_form_higher_charge_is_cancelled(self):
        self._asset_config()
        self._with_pay_question(charged=750)
        self.c.enable_full("FULL ACCESS", 60, max_robux=1000)
        r = self.c.fill_item("Vx Test Hair (Original)", submit=True)
        self.assertFalse(r["ok"])
        self.assertEqual(r["detail"], "fee_changed")
        self.assertFalse(self.paid)
        self.assertNotIn(950, [w["id"] for w in self.d.wins])  # the question was cancelled

    def test_await_upload_after_noah_pays(self):
        f = self._asset_config()
        self._with_pay_question()
        r = self.c.fill_item("Vx Test Hair (Original)")
        self.assertEqual((r["stage"], r["dialog"]), ("filled", DIALOG))
        self.assertEqual(self.c.await_upload(DIALOG, 2)["result"], "waiting")
        f["desc"] = "Made successfully"  # typed text is not Roblox's answer either... unless new
        self.d.on_click(895, 770, "left")  # Noah clicks the fee button: the question is not a result
        self.assertEqual(self.c.await_upload(DIALOG, 2)["result"], "waiting")
        self.d.on_click(842, 542, "left")  # Noah pays
        res = self.c.await_upload(DIALOG, 5)
        self.assertEqual(res["result"], "uploaded")
        self.assertIn(("mark_uploaded", "Vx Test Hair (Original)"), self.plugin_log)
        with self.assertRaises(Refused):
            self.c.await_upload(DIALOG, 1)  # done with

    def test_await_upload_ignores_text_that_was_already_there(self):
        f = self._asset_config()
        f["desc"] = "Uploaded successfully before"
        self.b.items[0]["description"] = "Uploaded successfully before"
        r = self.c.fill_item("Vx Test Hair (Original)")
        self.assertTrue(r["ok"], r)
        self.assertEqual(self.c.await_upload(DIALOG, 2)["result"], "waiting")

    def test_stop_at_confirm_names_the_upload_window(self):
        self._asset_config()
        self._with_pay_question()
        self.c.enable_full("FULL ACCESS", 60, max_uploads=3)
        r = self.c.fill_item("Vx Test Hair (Original)", submit=True, stop_at_confirm=True)
        self.assertEqual((r["window"], r["dialog"]), (950, DIALOG))
        self.d.on_click(842, 542, "left")
        self.assertEqual(self.c.await_upload(DIALOG, 5)["result"], "uploaded")

    def test_hint_text_on_the_form_is_not_an_error(self):
        self.d.window_els = [{"type": "Text", "name": "Description must not exceed 1000 characters"}]
        r = self.c.fill_item(ITEM["title"])
        self.assertTrue(r["ok"], r)

    # --- the open step (Grok Bot's report: dialog never opened, then "couldn't find the Title box")

    def test_plugin_opens_save_to_roblox_no_menus(self):
        self.b.items[0]["id"] = "item-1"
        self.plugin.on_open_save = lambda: self.d.wins.append(
            {"id": DIALOG, "title": "Save to Roblox", "rect": [500, 200, 1100, 800]})
        r = self.c.fill_item(ITEM["title"])
        self.assertTrue(r["ok"], r)
        self.assertIn(("open_save", ITEM["title"]), self.plugin_log)
        self.assertEqual([c for c in clicks(self.d) if c[3] == "right"], [])  # no right-click menus
        self.assertNotIn(("key", "apps"), self.d.actions)
        self.assertTrue(any("by the plugin" in st for st in r["steps"]), r["steps"])

    def test_plugin_open_that_shows_nothing_falls_back_to_the_menu(self):
        self.b.items[0]["id"] = "item-1"
        self.plugin.on_open_save = lambda: None  # Studio didn't open anything
        r = self.c.fill_item(ITEM["title"])
        self.assertTrue(r["ok"], r)
        self.assertTrue([c for c in clicks(self.d) if c[3] == "right"])  # the Explorer menu way, as before

    def test_place_named_upload_is_not_taken_for_the_dialog(self):
        self.d.wins[0]["title"] = "UGC Uploads - Roblox Studio"  # title has "upload" in it
        r = self.c.fill_item(ITEM["title"])
        self.assertTrue(r["ok"], r)
        self.assertIn(("key", "apps"), self.d.actions)  # it really opened the window
        self.assertTrue(any("opened \"Save to Roblox\"" in st for st in r["steps"]))

    def test_dialog_never_opens_retries_then_says_which_step(self):
        self.d.wins[0]["title"] = "UGC Uploads - Roblox Studio"
        self.d.on_click = lambda x, y, button: None  # menu click does nothing
        r = self.c.fill_item(ITEM["title"])
        self.assertFalse(r["ok"])
        self.assertEqual(r["stage"], "open")
        self.assertEqual(r["detail"], "no_window")
        self.assertEqual(r["failed_step"], "3/6 open Save to Roblox")
        self.assertTrue(r["message"].startswith("Stopped at step 3/6 open Save to Roblox:"), r["message"])
        self.assertIn("after 2 tries", r["message"])
        self.assertIn("UGC Uploads - Roblox Studio", r["message"])  # lists the windows it saw
        self.assertEqual(len(menu_opens(self.d)), 2)  # retried once
        self.assertIn(("select", ITEM["title"]), self.plugin_log)  # re-selected before retrying
        self.assertEqual([a for a in self.d.actions if a[0] == "paste"], [])  # never typed into the main window
        self.assertNotIn("Title box", r["message"])

    def test_opens_on_the_second_try(self):
        tries = {"n": 0}

        def on_click(x, y, button):
            if (x, y) == (105, 140):
                tries["n"] += 1
                if tries["n"] == 2:
                    self.d.wins.append({"id": DIALOG, "title": "Asset Configuration", "rect": [500, 200, 1100, 800]})
        self.d.on_click = on_click
        r = self.c.fill_item(ITEM["title"])
        self.assertTrue(r["ok"], r)
        self.assertTrue(any("retrying the open step" in st for st in r["steps"]))

    def test_no_menu_item_is_reported(self):
        self.d.menu = None
        r = self.c.fill_item(ITEM["title"])
        self.assertFalse(r["ok"])
        self.assertEqual(r["detail"], "no_menu_item")
        self.assertIn("Explorer menu", r["message"])
        self.assertIn("menu key", r["message"])
        self.assertIn("right-click at x=105, y=110", r["message"])

    def test_window_without_title_box_is_reported(self):
        self.d.control_windows = {303}
        self.d.window_els = [{"type": "Text", "name": "Something else"}, {"type": "Button", "name": "Close"},
                             {"type": "Text", "name": "Other"}]
        r = self.c.fill_item(ITEM["title"])
        self.assertFalse(r["ok"])
        self.assertEqual(r["detail"], "not_a_form")
        self.assertIn("studioctl text --window", r["message"])

    def test_nothing_selected_is_reported(self):
        self.d.selected_row = None
        r = self.c.fill_item(ITEM["title"])
        self.assertFalse(r["ok"])
        self.assertEqual(r["detail"], "no_selection")
        self.assertEqual(clicks(self.d), [])

    def test_unexpected_title_with_the_form_counts(self):
        def on_click(x, y, button):
            if (x, y) == (105, 140):
                self.d.wins.append({"id": DIALOG, "title": "Roblox", "rect": [500, 200, 1100, 800]})
        self.d.on_click = on_click
        r = self.c.fill_item(ITEM["title"])
        self.assertTrue(r["ok"], r)

    def test_fill_failure_names_its_step(self):
        self.d.values["Title"] = "Something else"
        r = self.c.fill_item(ITEM["title"])
        self.assertEqual(r["stage"], "fill")
        self.assertTrue(r["message"].startswith("Stopped at step 4/6 fill the form:"), r["message"])

    # --- Grok Bot's 2nd report: two Explorer rows with the same name, Windows can't see the selection

    def _two_rows(self):
        self.b.items[0]["id"] = "item-7"
        self.b.items[0]["path"] = ["Workspace", "SecretCo UGC", ITEM["title"], ITEM["title"]]
        self.plugin.selected = None
        self.d.selected_row = None  # Studio's Explorer doesn't tell Windows what's selected
        folder = {"rect": [20, 642, 220, 662], "ancestors": ["SecretCo UGC"]}
        acc = {"rect": [40, 664, 240, 684], "ancestors": ["SecretCo UGC", ITEM["title"]]}
        self.d.explorer_rows = lambda name: [folder, acc] if name == ITEM["title"] else []
        base = self.d.on_click

        def on_click(x, y, button):
            if button == "left" and (x, y) == (120, 652):
                self.plugin.selected = "folder"
            elif (x, y) == (140, 674):
                self.plugin.selected = "item-7"
            elif (x, y) == (105, 140):
                self.assertEqual(self.plugin.selected, "item-7")  # menu only after the right row is confirmed
            base(x, y, button)
        self.d.on_click = on_click
        self.d.menu = [30, 130, 180, 150]

    def test_same_name_rows_picks_the_accessory_and_verifies(self):
        self._two_rows()
        r = self.c.fill_item(ITEM["title"])
        self.assertTrue(r["ok"], r)
        lefts = [c for c in clicks(self.d) if c[3] == "left" and c[2] in (652, 674)]
        self.assertEqual(lefts[0][1:3], (140, 674))  # deeper row (the Accessory) tried first
        self.assertIn(("click", 140, 674, "right", False), clicks(self.d))
        self.assertTrue(any("checked with the plugin" in st for st in r["steps"]))

    def test_right_click_lands_in_a_rename_box_then_menu_key(self):
        # Claude Code's report: the right-click got a text box's menu (Undo, Cut, Copy, Paste...)
        # because Studio started renaming the row. Escape out (the name is kept) and use the menu key.
        self._two_rows()
        d = self.d
        state = {"renaming": False, "menu": None}
        base_click, base_press = d.on_click, d.press

        def on_click(x, y, button):
            base_click(x, y, button)
            if button == "right" and (x, y) == (140, 674):
                state["renaming"], state["menu"] = True, "text"

        def press(key):
            base_press(key)
            if key == "escape":
                if state["menu"]:
                    state["menu"] = None
                else:
                    state["renaming"] = False
            elif key == "apps" and not state["renaming"]:
                state["menu"] = "explorer"
        d.on_click, d.press = on_click, press
        d.find_menu_item = lambda prefixes: [30, 130, 180, 150] if state["menu"] == "explorer" else None
        d.menu_items = lambda: (["Undo\tCtrl+Z", "Redo\tCtrl+Y", "Cut\tCtrl+X", "Copy\tCtrl+C", "Paste\tCtrl+V",
                                 "Delete", "Select All"] if state["menu"] == "text" else [])
        d.element_chain = lambda x, y: ([(ITEM["title"], "Edit")] if state["renaming"] and (x, y) == (140, 674)
                                        else [("Studio canvas", "Pane")])
        r = self.c.fill_item(ITEM["title"])
        self.assertTrue(r["ok"], r)
        self.assertIn(("key", "apps"), d.actions)
        self.assertNotIn(("key", "enter"), d.actions)  # Enter would keep a half-typed name
        self.assertEqual([a[1] for a in d.actions if a[0] == "paste"], [ITEM["title"], ITEM["description"]])
        self.assertTrue(any("rename box" in st for st in r["steps"]), r["steps"])
        self.assertTrue(any("menu key" in st for st in r["steps"]), r["steps"])

    def test_escape_never_goes_to_another_app(self):
        self._two_rows()
        self.d.menu = None
        self.d.menu_items = lambda: ["Undo", "Cut", "Copy", "Paste"]
        self.d.front = False  # Studio can't be brought in front (e.g. the AI's terminal is)
        self.c.fill_item(ITEM["title"])
        self.assertNotIn(("key", "escape"), self.d.actions)
        self.assertNotIn(("key", "apps"), self.d.actions)

    def test_explorer_rows_invisible_to_windows_reads_the_screen(self):
        # Claude Code's 2nd report: Windows can't see the Explorer's rows at all; the only elements
        # named after the item are the Properties panel's Name and Parent values. Those must never
        # be clicked; the Explorer row is found by reading the screen and checked with the plugin.
        self._two_rows()
        d = self.d
        d.explorer_rows = lambda name: []
        d.selected_row = None
        props = [[1800, 634, 1900, 654], [1800, 656, 1900, 676]]  # Name / Parent values
        d.named_elements = lambda name: props if name == ITEM["title"] else []
        d.ocr = lambda rect: [
            ("Explorer", (1700, 150, 1760, 166)),
            ("SecretCo UGC", (1720, 300, 1830, 316)),
            (ITEM["title"], (1735, 322, 1900, 338)),           # the folder
            (ITEM["title"].replace("(", "( "), (1750, 344, 1910, 360)),  # the Accessory (OCR adds a space)
            ("Handle", (1765, 366, 1820, 382)),
            ("Name", (1700, 636, 1740, 652)), (ITEM["title"], (1800, 636, 1900, 652)),
            ("Parent", (1700, 658, 1750, 674)), (ITEM["title"], (1800, 658, 1900, 674)),
        ]
        base = d.on_click

        def on_click(x, y, button):
            self.assertLess(y, 600, "clicked the Properties panel")
            if (x, y) == ((1735 + 1900) // 2, (320 + 340) // 2):
                self.plugin.selected = "folder"
            elif (x, y) == ((1750 + 1910) // 2, (342 + 362) // 2):
                self.plugin.selected = "item-7"
            elif (x, y) == (105, 140):
                self.assertEqual(self.plugin.selected, "item-7")
            base(x, y, button)
        d.on_click = on_click
        r = self.c.fill_item(ITEM["title"])
        self.assertTrue(r["ok"], r)
        self.assertTrue(any("read off the screen" in st for st in r["steps"]), r["steps"])
        lefts = [c for c in clicks(d) if c[3] == "left" and c[2] < 600]
        self.assertEqual(lefts[0][1:3], ((1750 + 1910) // 2, (342 + 362) // 2))  # deeper row first: the Accessory

    def test_screen_reading_skips_the_plugins_list_and_covered_text(self):
        self._two_rows()
        d = self.d
        d.explorer_rows = lambda name: []
        d.selected_row = None
        d.named_elements = lambda name: []
        d.ocr = lambda rect: [
            ("3. " + ITEM["title"], (40, 400, 300, 416)),   # the plugin's own list button
            ("✓ " + ITEM["title"], (40, 430, 300, 446)),
            (ITEM["title"], (1300, 500, 1460, 516)),        # under Studio Control's window
        ]
        base = d.root_at
        d.root_at = lambda x, y: ({"id": 777, "title": "Secret Co Studio Control", "rect": [1200, 0, 1600, 900],
                                   "studio": False, "own": True} if x >= 1200 else base(x, y))
        r = self.c.fill_item(ITEM["title"])
        self.assertFalse(r["ok"])
        self.assertEqual(r["detail"], "no_row")
        self.assertEqual([c for c in clicks(d) if c[2] in (408, 438, 508)], [])  # none of them clicked

    def test_screen_is_only_read_with_studio_in_front(self):
        self._two_rows()
        d = self.d
        d.explorer_rows = lambda name: []
        d.selected_row = None
        read = []
        d.ocr = lambda rect: read.append(rect) or []
        d.front = False
        r = self.c.fill_item(ITEM["title"])
        self.assertFalse(r["ok"])
        self.assertEqual(read, [])
        self.assertNotIn(("key", "apps"), d.actions)

    def test_ocr_mixups_still_match_the_title(self):
        from studiocontrol import fillitem as F
        self.assertTrue(F._same_text("Vx Test Hair (0riginal)", "Vx Test Hair (Original)"))
        self.assertTrue(F._same_text("Vx TestHair (Original)", "Vx Test Hair (Original)"))
        self.assertFalse(F._same_text("3. Vx Test Hair (Original)", "Vx Test Hair (Original)"))
        self.assertFalse(F._same_text("Vx Test Hair (Black)", "Vx Test Hair (Original)"))

    def test_no_explorer_rows_and_no_ocr_says_so(self):
        self._two_rows()
        self.d.explorer_rows = lambda name: []
        self.d.ocr = lambda rect: None
        r = self.c.fill_item(ITEM["title"])
        self.assertFalse(r["ok"])
        self.assertEqual(r["detail"], "no_row")
        self.assertIn("can't read the screen", r["message"])
        self.assertEqual([c for c in clicks(self.d) if c[3] == "right"], [])

    def _submenu_studio(self, sub_opens=True):
        """Newer Studio: the right-click menu is its own window and "Save to Roblox" sits in a
        "Save / Export" submenu (another window)."""
        self._two_rows()
        d = self.d
        MENU, SUB = 901, 902
        d.elements[(114, 324)] = [("Save / Export", "MenuItem")]
        state = {"menu": False, "sub": False}
        base_click, base_press = d.on_click, d.press

        def wins_now():
            ws = [w for w in d.wins if w["id"] not in (MENU, SUB)]
            if state["menu"]:
                ws.append({"id": MENU, "title": "RobloxStudio", "rect": [0, 0, 229, 366]})
            if state["sub"]:
                ws.append({"id": SUB, "title": "RobloxStudio", "rect": [229, 300, 450, 420]})
            d.wins = ws

        def on_click(x, y, button):
            if button == "right" and (x, y) == (140, 674):
                state["menu"] = True
            elif (x, y) == (114, 324) and sub_opens:
                state["sub"] = True
            elif (x, y) == (105, 140) and state["sub"]:
                state["menu"] = state["sub"] = False
            wins_now()
            base_click(x, y, button)

        def press(key):
            base_press(key)
            if key == "escape":
                if state["sub"]:
                    state["sub"] = False
                else:
                    state["menu"] = False
                wins_now()
        d.on_click, d.press = on_click, press
        d.find_menu_item = lambda prefixes: (
            [30, 130, 180, 150] if state["sub"] and any(p.lower().startswith("save to roblox") for p in prefixes)
            else [60, 314, 168, 334] if state["menu"] and any(p.lower().startswith("save / export") for p in prefixes)
            else None)
        d.menu_items = lambda: (["Copy As", "Insert", "Hierarchy", "Save / Export"] if state["menu"] else [])
        return state

    def test_save_to_roblox_inside_the_save_export_submenu(self):
        state = self._submenu_studio()
        r = self.c.fill_item(ITEM["title"])
        self.assertTrue(r["ok"], r)
        self.assertIn(("click", 114, 324, "left", False), clicks(self.d))  # opened "Save / Export"
        self.assertIn(("click", 105, 140, "left", False), clicks(self.d))  # then "Save to Roblox..."
        self.assertTrue(any("Save / Export" in st for st in r["steps"]), r["steps"])
        self.assertFalse(state["menu"])

    def test_submenu_that_never_shows_it_is_closed_and_reported(self):
        state = self._submenu_studio(sub_opens=False)
        r = self.c.fill_item(ITEM["title"])
        self.assertFalse(r["ok"])
        self.assertEqual(r["detail"], "no_menu_item")
        self.assertIn("Save / Export", r["message"])
        self.assertFalse(state["menu"] or state["sub"])  # never left a menu open

    def test_menu_items_only_readable_like_text_does(self):
        # Claude Code's 3rd report: the menu window opens, `text --window` lists its items, but the
        # menu search found nothing. The new pop-up windows are now read the way `text` reads them.
        state = self._submenu_studio()
        d = self.d
        d.find_menu_item = lambda prefixes: None
        d.menu_items = lambda: []
        d.window_els = []

        def els(wid):
            if wid == 901 and state["menu"]:
                return [{"type": "MenuItem", "name": "Copy As", "rect": [60, 45, 168, 65]},
                        {"type": "MenuItem", "name": "Save / Export", "rect": [60, 314, 168, 334]}]
            if wid == 902 and state["sub"]:
                return [{"type": "MenuItem", "name": "Save to Roblox...", "rect": [30, 130, 180, 150]}]
            return []
        d.window_elements = els
        r = self.c.fill_item(ITEM["title"])
        self.assertTrue(r["ok"], r)
        self.assertTrue(r["steps"][0].startswith("Studio Control "))  # the version, to tell builds apart
        rights = [c for c in clicks(d) if c[3] == "right"]
        self.assertEqual(len(rights), 1)  # the first right-click (row still selected) was enough

    def _unreadable_submenu(self, sub_lines):
        """Claude Code's 4th report: the submenu window has no elements Windows can read."""
        state = self._submenu_studio()
        d = self.d
        d.find_menu_item = lambda prefixes: ([60, 314, 168, 334] if state["menu"] and not state["sub"]
                                             and any(p.lower().startswith("save / export") for p in prefixes) else None)
        d.menu_items = lambda: (["Copy As", "Insert", "Hierarchy", "Save / Export"] if state["menu"] else [])
        d.window_elements = lambda wid: []
        d.ocr = lambda rect: (sub_lines if state["sub"] and rect == [229, 300, 450, 420] else [])
        base = d.on_click

        def on_click(x, y, button):
            if state["sub"] and 300 <= y <= 420 and x > 229:
                self.picked = y
                state["menu"] = state["sub"] = False
                if y == (305 + 320) // 2:
                    d.wins.append({"id": DIALOG, "title": "Save to Roblox", "rect": [500, 200, 1100, 800]})
            base(x, y, button)
        d.on_click = on_click
        self.picked = None
        return state

    def test_unreadable_submenu_is_read_off_the_screen(self):
        self._unreadable_submenu([("Save to Roblox...", (240, 305, 380, 320)), ("Save to File...", (240, 327, 370, 342)),
                                  ("Export as Obj", (240, 349, 360, 364)), ("Export as glTF", (240, 371, 365, 386))])
        r = self.c.fill_item(ITEM["title"])
        self.assertTrue(r["ok"], r)
        self.assertEqual(self.picked, (305 + 320) // 2)  # the "Save to Roblox..." line
        self.assertNotIn(("key", "enter"), self.d.actions)  # chosen by a checked click, never a blind Enter

    def test_submenu_without_save_to_roblox_is_never_guessed(self):
        state = self._unreadable_submenu([("Save to File...", (240, 305, 370, 320)), ("Export as Obj", (240, 327, 360, 342))])
        r = self.c.fill_item(ITEM["title"])
        self.assertFalse(r["ok"])
        self.assertIsNone(self.picked)  # "Save to File..." is never clicked
        self.assertNotIn(("key", "enter"), self.d.actions)
        self.assertFalse(state["menu"] or state["sub"])  # every menu closed before STOPPED
        self.assertTrue(any("Save to File" in st for st in r["steps"]), r["steps"])  # says what it read

    def test_ai_may_open_the_save_export_submenu_but_not_other_save_items(self):
        pol = P.Policy({})
        self.assertIsNone(pol.blocked_click([("Save / Export", "MenuItem")]))
        self.assertIsNone(pol.blocked_click([("Save to Roblox...", "MenuItem")]))
        self.assertIsNotNone(pol.blocked_click([("Publish to Roblox...", "MenuItem")]))

    def test_same_name_rows_wrong_one_first_then_right(self):
        self._two_rows()
        self.b.items[0]["path"] = []  # no path help: still verifies each row
        self.d.explorer_rows = (lambda rows: (lambda name: rows))([{"rect": [40, 664, 240, 684], "ancestors": []},
                                                                    {"rect": [60, 642, 180, 662], "ancestors": []}])
        # the more indented row here is the folder (x=60): clicking it selects the wrong thing
        base = self.d.on_click

        def on_click(x, y, button):
            if (x, y) == (120, 652):
                self.plugin.selected = "folder"
            base(x, y, button)
        self.d.on_click = on_click
        r = self.c.fill_item(ITEM["title"])
        self.assertTrue(r["ok"], r)

    def test_no_row_selects_the_item_reports_it(self):
        self._two_rows()
        self.d.on_click = lambda x, y, button: setattr(self.plugin, "selected", "folder")
        r = self.c.fill_item(ITEM["title"])
        self.assertFalse(r["ok"])
        self.assertEqual(r["detail"], "wrong_selection")
        self.assertIn("none selected the Accessory", r["message"])
        self.assertFalse([c for c in clicks(self.d) if c[3] == "right"])  # never opened a menu on the wrong row

    def test_click_that_misses_the_explorer_does_not_count(self):
        # Grok Bot's 3rd report: the click landed on Properties' Name row; the item was still selected
        # from prep, so the old check passed. Now the selection is cleared before each click.
        self._two_rows()
        self.d.on_click = lambda x, y, button: None  # clicks select nothing in the Explorer
        r = self.c.fill_item(ITEM["title"])
        self.assertFalse(r["ok"])
        self.assertEqual(r["detail"], "wrong_selection")
        self.assertIn(("deselect", ITEM["title"]), self.plugin_log)
        self.assertFalse([c for c in clicks(self.d) if c[3] == "right"])

    def test_menu_without_save_to_roblox_says_what_it_offered(self):
        self.d.menu = None
        self.d.menu_items = lambda: ["Cut", "Copy", "Rename"]
        r = self.c.fill_item(ITEM["title"])
        self.assertEqual(r["detail"], "no_menu_item")
        self.assertIn("it offered: Cut, Copy, Rename", r["message"])

    def test_duplicate_titles_need_the_id(self):
        twin = dict(ITEM, id="item-8", path=["Workspace", "Other", ITEM["title"]])
        self.b.items[0]["id"] = "item-7"
        self.b.items.append(twin)
        r = self.c.fill_item(ITEM["title"])
        self.assertFalse(r["ok"])
        self.assertEqual(r["detail"], "duplicate_title")
        self.assertIn("item-7", r["message"])
        self.assertIn("item-8", r["message"])
        r = self.c.fill_item("item-8")
        self.assertTrue(r["ok"], r)
        self.assertIn(("prep", ITEM["title"]), self.plugin_log)

    def test_without_plugin_uses_the_selection(self):
        self.b.last_sync = None  # plugin not connected
        self.c.load_list(json.dumps({"format": "secretco-upload-queue", "version": 1, "items": [dict(ITEM)]}))
        r = self.c.fill_item(ITEM["title"])
        self.assertTrue(r["ok"], r)
        self.assertTrue(any("AI helper mode is off" in st for st in r["steps"][:2]), r["steps"])

    def test_items_from_plugin_or_list(self):
        self.assertEqual(self.c.items()["source"], "plugin")
        self.b.last_sync = None
        with self.assertRaises(Refused):
            self.c.items()


class DrawnDropdownTests(unittest.TestCase):
    """The Creator list on Roblox's upload form: Studio draws it, so it's read off the screen."""

    CREATORS = ["Me", "Secret UGC Official", "Saturn Creation's", "Secret UGC Private Uploads", "Secret Enterprise",
                "Empirical UGC", "PDS | Private Development Studio", "Secret Co", "LIMTD.", "Train Wreck Studios",
                "VX Designs LLC"]

    def setUp(self):
        from studiocontrol import fillitem
        self.fi = fillitem
        test = self
        self.st = {"creator": "Me", "open": False, "off": 0, "discard": False, "clicks": [], "keys": [], "wheel": 0}
        st = self.st

        class D:
            def move(self, x, y):
                st["mouse"] = (x, y)

            def scroll(self, x, y, clicks):
                st["mouse"] = (x, y)
                st["wheel"] += 1
                if st["open"]:
                    st["off"] = max(0, min(len(test.CREATORS) - 5, st["off"] - clicks))

            def press(self, key):
                st["keys"].append(key)
                if key == "escape" and st["open"]:
                    st["discard"] = True  # Roblox: "Would you like to discard all changes?"

        class Ctl:
            d = D()

            def _click_screen(self, x, y, button, double, w, spend_as=None):
                st["clicks"].append((x, y))
                for t, rc in test.lines():
                    if (x, y) == ((rc[0] + rc[2]) // 2, (rc[1] + rc[3]) // 2):
                        if st["discard"]:
                            if t == "Cancel":
                                st["discard"] = False
                            elif t == "Discard":
                                raise AssertionError("clicked Discard")
                            return
                        if st["open"] and rc[1] < 420:  # a row of the list (it opens ABOVE the box)
                            st["creator"], st["open"] = t, False
                            return
                        if t in ("Creator", st["creator"]):
                            st["open"] = not st["open"]
                            return

            def sleep(self, s):
                pass

        class Sc:
            dlg = {"id": DIALOG, "rect": [500, 200, 1100, 800]}

            def read(self):
                return test.lines()

            def label(self, lines, names):
                return next((rc for t, rc in lines if t in names), None)

            def row(self, lines, lab):
                return sorted([(t, rc) for t, rc in lines if abs((rc[1] + rc[3]) / 2 - (lab[1] + lab[3]) / 2) <= 12
                               and rc[0] > lab[2] - 2], key=lambda x: x[1][0])

            def box_point(self, lab):
                return 760, 440
        self.ctl, self.sc = Ctl(), Sc()

    def lines(self):
        st = self.st
        out = [("Creator", (520, 430, 600, 450)), (st["creator"], (700, 430, 820, 450)), ("Cancel", (960, 760, 1020, 780))]
        if st["open"]:
            for i, o in enumerate(self.CREATORS[st["off"]:st["off"] + 5]):
                rc = (700, 300 + 22 * i, 900, 316 + 22 * i)
                mx, my = st.get("mouse", (0, 0))
                if rc[0] <= mx <= rc[2] and rc[1] - 3 <= my <= rc[3] + 3:
                    o = "nau" if o == "Hair" else o[::-1]  # the highlighted row under the mouse reads badly
                out.append((o, rc))
        if st["discard"]:
            out += [("Would you like to discard all changes?", (620, 500, 980, 516)),
                    ("Discard", (700, 540, 760, 556)), ("Cancel", (800, 540, 860, 556))]
        return out

    def test_scrolls_a_list_that_opens_above_the_box_to_the_exact_name(self):
        notes = []
        self.fi._choose_screen(self.ctl, self.sc, {"choose": ["Creator"]}, ["Secret Co"], notes.append)
        self.assertEqual(self.st["creator"], "Secret Co")
        self.assertGreater(self.st["wheel"], 0)
        self.assertEqual(self.st["keys"], [])

    def test_a_row_under_the_mouse_is_read_again_once_the_mouse_moves_off(self):
        self.CREATORS = ["Body", "Head", "Shoes", "Avatar Animations", "Back Accessory", "Dress Skirt Accessory",
                         "Eye Makeup", "Face Accessory", "Front Accessory", "Hair", "Hat", "Jacket Accessory",
                         "Lip Makeup", "Neck Accessory"]
        self.fi._choose_screen(self.ctl, self.sc, {"choose": ["Creator"]}, ["Hair"], lambda m: None)
        self.assertEqual(self.st["creator"], "Hair")

    def test_one_letter_misread_counts_for_a_category_but_never_for_a_group(self):
        self.assertTrue(self.fi._near("Hlair", "Hair"))
        self.assertTrue(self.fi._near("Hai", "Hair"))
        self.assertFalse(self.fi._near("Hat", "Hair"))
        self.assertFalse(self.fi._near("nau", "Hair"))
        self.assertFalse(self.fi._near("Secret Corp", "Secret Co"))  # names: exact only
        # a one-word group name one letter off: only the recipe's "exact" flag stops it
        self.CREATORS = ["Me", "SecretCq", "Other"]
        self.assertTrue(self.fi._near("SecretCq", "SecretCo"))
        with self.assertRaises(self.fi.FillError):
            self.fi._choose_screen(self.ctl, self.sc, {"choose": ["Creator"], "exact": True}, ["SecretCo"], lambda m: None)
        self.assertEqual(self.st["creator"], "Me")
        creator = next(f for f in self.fi.DEFAULT_RECIPE["fields"] if "Creator" in f.get("choose", []))
        self.assertTrue(creator["exact"])  # the shipped recipe keeps it
        saved = {"fields": [{"choose": ["Creator"], "option": "{creator}"}]}  # an old saved recipe without it
        ctl = type("C", (), {"fill_recipe": saved})()
        self.assertTrue(self.fi._recipe(ctl)["fields"][0]["exact"])

    def test_not_found_closes_the_list_without_escape(self):
        with self.assertRaises(self.fi.FillError) as e:
            self.fi._choose_screen(self.ctl, self.sc, {"choose": ["Creator"]}, ["Nobody Group"], lambda m: None)
        self.assertEqual(e.exception.detail, "no_option")
        self.assertEqual(self.st["keys"], [])  # never Escape (it asks to discard the whole form)
        self.assertFalse(self.st["open"])
        self.assertEqual(self.st["creator"], "Me")
        self.assertIn("VX Designs LLC", e.exception.extra["seen"])  # it scrolled to the end

    def test_a_discard_question_is_answered_cancel(self):
        self.st["discard"] = True
        self.assertTrue(self.fi._cancel_discard(self.ctl, self.sc))
        self.assertFalse(self.st["discard"])
        self.assertIn((830, 548), self.st["clicks"])  # the question's Cancel, not the form's

    def test_form_text_about_discarding_clicks_nothing(self):
        orig = self.lines
        self.lines = lambda: orig() + [("Please discard old versions? Changes are kept.", (520, 600, 900, 616))]
        self.assertFalse(self.fi._cancel_discard(self.ctl, self.sc))
        self.assertEqual(self.st["clicks"], [])  # never the form's own Cancel


class LearnTests(unittest.TestCase):
    """studioctl learn: ids and hair types are checked before the plugin sees them."""

    def setUp(self):
        test = self
        self.sent = []
        self.ops = ["learn_hairs"]

        self.polls = 0

        class Bridge:
            easy = None
            learn = None

            def connected(self):
                return True

            def supports(self, op):
                return op in test.ops

            def command(self, op, title, timeout=8.0, wait=None, item=None, args=None):
                test.sent.append((op, timeout, args))
                if args.get("action") == "learn":
                    self.learn = {"seq": 6, "state": "done", "message": "old run"}  # an earlier run's result
                    return {"ok": True, "message": "Measuring…", "learn_seq": 7}
                return {"ok": True, "message": "Wolfcut: 3 hair(s)", "data": {"used": True}}

        def sleep(s):  # the plugin finishes after a few syncs
            self.polls += 1
            if self.polls == 3:
                self.c.bridge.learn = {"seq": 7, "state": "done", "done": 2, "total": 2,
                                       "message": "Wolfcut: 3 hair(s)", "data": {"used": True}}
        self.c = Controller(FakeDriver(), {"min_seconds_between_actions": 0}, sleep=sleep)
        self.c.bridge = Bridge()

    def test_ids_from_numbers_and_catalog_links_deduped(self):
        r = self.c.plugin_learn("learn", "Wolfcut", [123456, "https://www.roblox.com/catalog/7654321/Cute-Hair", "123456", True])
        self.assertTrue(r["ok"])
        self.assertEqual(r["data"], {"used": True})
        self.assertEqual(r["message"], "Wolfcut: 3 hair(s)")  # this run's result, not the older one
        self.assertEqual(self.polls, 3)
        op, timeout, args = self.sent[0]
        self.assertEqual(op, "learn_hairs")
        self.assertEqual(args, {"action": "learn", "hair_type": "Wolfcut", "ids": [123456, 7654321]})

    def test_learn_that_never_finishes_times_out_politely(self):
        clock = [0.0]
        old = time.monotonic
        time.monotonic = lambda: clock[0]
        self.c.sleep = lambda s: clock.__setitem__(0, clock[0] + 5)
        try:
            r = self.c.plugin_learn("learn", "Wolfcut", [123456])
        finally:
            time.monotonic = old
        self.assertFalse(r["ok"])
        self.assertIn("learn --show", r["message"])

    def test_bridge_keeps_the_learn_progress(self):
        b = bridge_mod.Bridge()
        b.sync({"items": [], "ops": ["learn_hairs"], "instance": "x", "learn": {"seq": 1, "state": "running", "done": 1}})
        self.assertEqual(b.learn["state"], "running")

    def test_refusals(self):
        for action, hair, ids in [("learn", "Wolfcut", []), ("learn", None, [123456]), ("learn", "Wolf cut!", [123456]),
                                  ("learn", "Wolfcut", list(range(100000, 100016))), ("delete", None, None)]:
            with self.assertRaises(Refused):
                self.c.plugin_learn(action, hair, ids)
        self.assertEqual(self.sent, [])

    def test_show_and_reset_send_no_ids(self):
        self.c.plugin_learn("show", None, [123456])
        self.c.plugin_learn("reset", "Bun", None)
        self.assertEqual([a for _, _, a in self.sent], [{"action": "show"}, {"action": "reset", "hair_type": "Bun"}])

    def test_old_plugin_is_told_to_update(self):
        self.ops = []
        with self.assertRaises(Refused) as cm:
            self.c.plugin_learn("show")
        self.assertIn("Install / update Studio plugin", str(cm.exception))

    def test_bridge_knows_what_the_plugin_supports(self):
        b = bridge_mod.Bridge()
        self.assertFalse(b.supports("learn_hairs"))
        b.sync({"items": [], "ops": ["select", "learn_hairs"], "instance": "x", "plugin_version": "1.18"})
        self.assertTrue(b.supports("learn_hairs"))
        self.assertFalse(b.supports("fly"))

    def test_client_learn_and_show(self):
        calls = []
        old = studioctl.post

        def post(url, key, path, body, timeout=30):
            calls.append((path, body))
            return {"ok": True, "message": "Wolfcut: 3 hair(s)", "data": {"Wolfcut": {}}}
        studioctl.post = post
        try:
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                self.assertEqual(studioctl.learn("u", "k", argparse.Namespace(ids=["123456", "234567"], hair_type="Wolfcut",
                                                                              show=False, reset=False, json=False)), 0)
                self.assertEqual(studioctl.learn("u", "k", argparse.Namespace(ids=[], hair_type=None, show=True,
                                                                              reset=False, json=True)), 0)
                self.assertEqual(studioctl.learn("u", "k", argparse.Namespace(ids=["123456"], hair_type=None, show=False,
                                                                              reset=False, json=False)), 1)
        finally:
            studioctl.post = old
        self.assertEqual(calls, [("/learn", {"action": "learn", "hair_type": "Wolfcut", "ids": ["123456", "234567"]}),
                                 ("/learn", {"action": "show"})])
        self.assertIn('"Wolfcut"', out.getvalue())


class FitViewTests(unittest.TestCase):
    """studioctl fit-view: point the 3D view at the dummy's head (no selecting, no F)."""

    def setUp(self):
        test = self
        self.sent = []
        self.ops = ["fit_view"]

        class Bridge:
            def connected(self):
                return True

            def supports(self, op):
                return op in test.ops

            def command(self, op, title, timeout=8.0, wait=None, item=None, args=None):
                test.sent.append((op, args))
                return {"ok": True, "message": "The 3D view shows the dummy's head"}
        self.c = Controller(FakeDriver(), {"min_seconds_between_actions": 0}, sleep=lambda s: None)
        self.c.bridge = Bridge()

    def test_angles(self):
        self.assertTrue(self.c.plugin_fit_view()["ok"])
        self.c.plugin_fit_view("side")
        self.assertEqual(self.sent, [("fit_view", {"angle": "three_quarter"}), ("fit_view", {"angle": "side"})])
        with self.assertRaises(Refused):
            self.c.plugin_fit_view("underneath")

    def test_old_plugin(self):
        self.ops = []
        with self.assertRaises(Refused) as cm:
            self.c.plugin_fit_view()
        self.assertIn("Install / update Studio plugin", str(cm.exception))

    def test_client_shot_uses_the_main_window(self):
        calls = []
        old = (studioctl.post, studioctl.get_json, studioctl.take_shot)
        studioctl.post = lambda url, key, path, body, timeout=30: calls.append((path, body)) or {"ok": True, "message": "shown"}
        studioctl.get_json = lambda url, key, path: {"windows": [
            {"id": 5, "title": "Asset Configuration", "rect": [0, 0, 900, 900]},
            {"id": 3, "title": "Place1 - Roblox Studio", "rect": [0, 0, 800, 600]}]}
        shots = []
        studioctl.take_shot = lambda conf, url, key, wid, mw, png: shots.append(wid) or "shot.png"
        try:
            out = io.StringIO()
            with unittest.mock.patch("studioctl.time.sleep"), contextlib.redirect_stdout(out):
                a = argparse.Namespace(window=None, max_width=None)
                code = studioctl.main_window_shot({}, "u", "k", a)
        finally:
            studioctl.post, studioctl.get_json, studioctl.take_shot = old
        self.assertEqual(code, 0)
        self.assertEqual(shots, [3])


class ThumbCameraTests(unittest.TestCase):
    """studioctl thumb / thumb-view: numbers are checked and clamped before the plugin sees them."""

    def setUp(self):
        test = self
        self.sent = []

        class Bridge:
            easy = {"stage": "awaiting_thumb"}

            def connected(self):
                return True

            def find(self, title):
                return {"title": "Bob Hair (Black)", "id": "b1"} if title in ("Bob Hair (Black)", "b1") else None

            def command(self, op, title, timeout=8.0, wait=None, item=None, args=None):
                test.sent.append((op, item, args))
                return {"ok": True, "message": "moved"}
        self.c = Controller(FakeDriver(), {"min_seconds_between_actions": 0}, sleep=lambda s: None)
        self.c.bridge = Bridge()

    def test_zoom_orbit_pitch_are_clamped(self):
        r = self.c.plugin_thumb("Bob Hair (Black)", {"zoom": 0.01, "orbit": 400, "pitch": -5})
        self.assertTrue(r["ok"])
        self.assertEqual(self.sent, [("thumb_adjust", "b1", {"zoom": 0.2, "orbit": 180.0, "pitch": -5.0})])

    def test_reset_and_view(self):
        self.c.plugin_thumb("b1", {"reset": True, "zoom": 2})
        self.c.plugin_thumb("b1", {}, view_only=True)
        self.assertEqual(self.sent, [("thumb_adjust", "b1", {"reset": True}), ("thumb_view", "b1", None)])

    def test_bad_values_and_unknown_items_are_refused(self):
        for change in ({"zoom": "near"}, {"orbit": True}, {"pitch": float("nan")}, {}):
            with self.assertRaises(Refused):
                self.c.plugin_thumb("b1", change)
        with self.assertRaises(Refused):
            self.c.plugin_thumb("nobody", {"zoom": 0.9})
        self.assertEqual(self.sent, [])


class BridgeTests(unittest.TestCase):
    def test_old_copy_of_the_plugin_is_left_out(self):
        # Studio loaded an old copy of the plugin next to the new one: the old one answered
        # "Unknown command open_save". Now only the new one gets commands and its items count.
        b = bridge_mod.Bridge()
        new = {"items": [dict(ITEM)], "instance": "n1", "plugin_version": "1.14", "ops": ["select", "open_save"]}
        old = {"items": [], "selected": None}
        b.sync(new)
        b._pending.append({"id": 1, "op": "open_save", "title": "x"})
        self.assertEqual(b.sync(old), {"commands": []})
        self.assertEqual(len(b.items), 1)  # the old copy's empty list didn't replace it
        self.assertEqual(len(b.sync(new)["commands"]), 1)
        info = b.plugin_info()
        self.assertEqual(info["copies"], 2)
        self.assertIn("2 copies", info["warning"])
        self.assertIn("1.14", info["versions"])

    def test_old_plugin_alone_is_reported(self):
        b = bridge_mod.Bridge()
        b.sync({"items": []})
        self.assertIn("old version", b.plugin_info()["warning"])
        b2 = bridge_mod.Bridge()
        b2.sync({"items": [], "instance": "a", "plugin_version": "1.14", "ops": ["open_save"]})
        self.assertIsNone(b2.plugin_info()["warning"])

    def test_not_connected(self):
        b = bridge_mod.Bridge()
        self.assertFalse(b.command("select", "x")["ok"])

    def test_http_round_trip(self):
        b = bridge_mod.Bridge()
        srv = bridge_mod.serve(b, 0)
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        port = srv.server_address[1]
        self.assertEqual(srv.server_address[0], "127.0.0.1")  # local only

        def post(path, body):
            req = urllib.request.Request(f"http://127.0.0.1:{port}{path}", data=json.dumps(body).encode(), method="POST",
                                         headers={"Content-Type": "application/json"})
            with urllib.request.urlopen(req, timeout=5) as r:
                return json.loads(r.read())

        # a web page (Origin header, no JSON type) is refused
        bad = urllib.request.Request(f"http://127.0.0.1:{port}/plugin/sync", data=b'{"items": []}', method="POST",
                                     headers={"Origin": "https://evil.example", "Content-Type": "text/plain"})
        with self.assertRaises(urllib.error.HTTPError) as e:
            urllib.request.urlopen(bad, timeout=5)
        self.assertEqual(e.exception.code, 403)
        post("/plugin/sync", {"items": [dict(ITEM)], "selected": None})
        result = {}

        def ask():
            result["r"] = b.command("select", ITEM["title"], timeout=5)

        t = threading.Thread(target=ask)
        t.start()
        cmds = []
        for _ in range(50):
            cmds = post("/plugin/sync", {"items": [dict(ITEM)]})["commands"]
            if cmds:
                break
            threading.Event().wait(0.05)
        self.assertEqual(cmds[0]["op"], "select")
        post("/plugin/result", {"id": cmds[0]["id"], "ok": True, "message": "selected"})
        t.join(5)
        self.assertTrue(result["r"]["ok"])
        srv.shutdown()
        srv.server_close()


class WaitTests(unittest.TestCase):
    def setUp(self):
        self.d = FakeDriver()
        self.n = [0]

        def sleep(s):
            self.n[0] += 1
            if self.n[0] == 3:
                self.trigger()
        self.trigger = lambda: None
        self.c = Controller(self.d, {}, sleep=sleep)
        self.c.screenshot(DIALOG)

    def test_text_appears(self):
        def trig():
            self.d.window_els = [{"type": "Text", "name": "Item uploaded successfully"}]
        self.trigger = trig
        r = self.c.wait_for(DIALOG, ["uploaded"], change=False, timeout=10)
        self.assertEqual(r["reason"], "text")
        self.assertIn("uploaded", r["matched"])

    def test_change_and_new_window_and_timeout(self):
        def trig():
            self.d.sig = b"b"
        self.trigger = trig
        self.assertEqual(self.c.wait_for(DIALOG, timeout=10)["reason"], "changed")

        self.n[0] = 0
        self.trigger = lambda: self.d.wins.append({"id": 404, "title": "Error", "rect": [0, 0, 300, 200]})
        r = self.c.wait_for(DIALOG, timeout=10, shot=True)
        self.assertEqual(r["reason"], "new window")
        self.assertEqual(r["screenshot"]["window"], 404)

        self.n[0] = 0
        self.trigger = lambda: None
        r = self.c.wait_for(DIALOG, change=False, timeout=2)
        self.assertEqual(r["reason"], "timeout")
        self.assertEqual(r["waited_s"], 2.0)


class OcrToolTests(unittest.TestCase):
    """wait --ocr and click --at-ocr: for words Studio draws itself (no UIA)."""

    def setUp(self):
        self.d = FakeDriver()
        self.d.fg = DIALOG
        self.n = [0]

        def sleep(s):
            self.n[0] += 1
            if self.n[0] == 3:
                self.trigger()
        self.trigger = lambda: None
        self.c = Controller(self.d, {"min_seconds_between_actions": 0}, sleep=sleep)

    def test_wait_ocr_sees_drawn_text(self):
        self.d.ocr_pages = [[("Validating...", (600, 300, 700, 320))]]

        def trig():
            self.d.ocr_pages = [[("Validation Succeeded", (600, 300, 760, 320))]]
        self.trigger = trig
        r = self.c.wait_for(DIALOG, ocr=["validation succeeded"], change=False, timeout=10)
        self.assertEqual(r["reason"], "text")
        self.assertEqual(r["matched"], "Validation Succeeded")

    def test_wait_ocr_never_reads_a_covered_window(self):
        self.d.fg = MAIN
        self.d.ocr_pages = [[("Validation Succeeded", (600, 300, 760, 320))]]
        self.assertEqual(self.c.wait_for(DIALOG, ocr=["validation succeeded"], change=False, timeout=2)["reason"], "timeout")

    def test_click_text_clicks_the_middle(self):
        self.d.ocr_pages = [[("Save to File...", (600, 300, 700, 320)), ("Save to Roblox...", (600, 330, 720, 350))]]
        r = self.c.click_text(DIALOG, "save to roblox")
        self.assertEqual(r["read"], "Save to Roblox...")
        self.assertIn(("click", 660, 340, "left", False), self.d.actions)
        self.assertEqual(r["at"], [160, 140])

    def test_click_text_ambiguous_needs_nth(self):
        self.d.ocr_pages = [[("Hair", (600, 400, 640, 420)), ("Hair", (600, 300, 640, 320))]]
        with self.assertRaises(Refused) as e:
            self.c.click_text(DIALOG, "Hair")
        self.assertIn("2 times", str(e.exception))
        self.c.click_text(DIALOG, "Hair", nth=1)
        self.assertIn(("click", 620, 310, "left", False), self.d.actions)

    def test_click_text_never_submits_in_normal_mode(self):
        for word in ("Submit", "Pay & Submit", "Buy Robux"):
            self.d.ocr_pages = [[(word, (900, 700, 960, 720))]]
            with self.assertRaises(Refused):
                self.c.click_text(DIALOG, word)
        self.assertFalse([a for a in self.d.actions if a[0] == "click"])

    def test_click_text_fee_button_is_submit(self):
        self.d.ocr_pages = [[("80", (880, 760, 910, 780)), ("Cancel", (960, 760, 1020, 780))]]
        with self.assertRaises(Refused):  # normal mode: the bare fee number is the Submit button
            self.c.click_text(DIALOG, "80")
        self.assertFalse([a for a in self.d.actions if a[0] == "click"])
        self.c.enable_full("FULL ACCESS", 60, max_uploads=2)
        r = self.c.click_text(DIALOG, "80")
        self.assertEqual(r["spend"], "Submit")
        self.assertEqual(self.c.spent, {"uploads": 1, "robux": 80})
        self.assertIsNone(self.c.fee_hint)

    def test_click_by_position_on_drawn_fee_button_is_refused(self):
        self.c.screenshot(DIALOG)
        self.d.elements[(895, 770)] = [("Asset Configuration", "Window")]
        self.d.ocr_spot = lambda rect: [("80", (880, 760, 910, 780)), ("Cancel", (960, 760, 1020, 780))]
        with self.assertRaises(Refused):
            self.c.click(DIALOG, 395, 570)
        self.d.elements[(990, 770)] = [("Asset Configuration", "Window")]
        self.c.click(DIALOG, 490, 570)  # Cancel is fine
        self.assertIn(("click", 990, 770, "left", False), self.d.actions)

    def test_fee_read_with_a_robux_glyph(self):
        for text in ("@80", "© 80", "◎ 80", "O80", "@8O", "80 Robux", "R$ 1,000"):
            self.d.ocr_pages = [[(text, (880, 760, 910, 780)), ("Cancel", (960, 760, 1020, 780))]]
            with self.assertRaises(Refused):
                self.c.click_text(DIALOG, text)
        self.c.screenshot(DIALOG)
        self.d.ocr_spot = lambda rect: [("@80", (880, 760, 910, 780)), ("Cancel", (1000, 760, 1060, 780))]
        for x in (850, 935, 945):  # the icon left of it, and past the number but nearer to it than to Cancel
            self.d.elements[(x, 770)] = [("Asset Configuration", "Window")]
            with self.assertRaises(Refused):
                self.c.click(DIALOG, x - 500, 570)
        self.d.elements[(1030, 770)] = [("Asset Configuration", "Window")]
        r = self.c.click(DIALOG, 530, 570)
        self.assertEqual(r["clicked"], "Cancel")  # names the word under the mouse, not "@80"

    def test_discard_closes_the_form(self):
        def press(key):
            self.d.actions.append(("key", key))
            if key == "escape":
                self.d.wins.append({"id": 960, "title": "RobloxStudio", "rect": [600, 400, 900, 500]})
        self.d.press = press
        self.d.ocr_pages = [[("Discard changes?", (610, 410, 760, 426)), ("Keep editing", (620, 470, 700, 486)),
                             ("Discard", (800, 470, 860, 486))]]

        def on_click(x, y, button):
            if (x, y) == (830, 478):
                self.d.wins = [w for w in self.d.wins if w["id"] not in (960, DIALOG)]
        self.d.on_click = on_click
        r = self.c.discard_upload(DIALOG)
        self.assertTrue(r["closed"])
        self.assertEqual(r["clicked"], "Discard")
        with self.assertRaises(Refused):
            self.c.discard_upload(MAIN)

    def test_click_text_missing_lists_what_it_saw(self):
        self.d.ocr_pages = [[("Cancel", (900, 700, 960, 720))]]
        with self.assertRaises(Refused) as e:
            self.c.click_text(DIALOG, "Save to Roblox")
        self.assertIn('"Cancel"', str(e.exception))


class PickTests(unittest.TestCase):
    """studioctl pick: Studio's own file picker, filled in for the AI - only from allowed folders."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dl = os.path.join(self.tmp.name, "Downloads")
        self.hair = os.path.join(self.dl, "bob")
        os.makedirs(self.hair)
        for n in ("bob_black.png", "bob_pink_pastel.png", "notes.txt", "bob.obj"):
            with open(os.path.join(self.hair, n), "wb") as f:
                f.write(b"x" * 10)
        self.elsewhere = os.path.join(self.tmp.name, "Documents")
        os.makedirs(self.elsewhere)
        with open(os.path.join(self.elsewhere, "a.png"), "wb") as f:
            f.write(b"x")
        self.d = FakeDriver()
        self.typed = []
        test = self

        class Bridge:
            easy = None

            def connected(self):
                return True

            seq = 0
            kind = None

            def command(self, op, title, timeout=8.0, wait=None, item=None, args=None):
                test.typed.append(("op", op))
                test.d.wins.append({"id": 700, "title": "Open", "rect": [300, 200, 1100, 700]})
                self.seq += 1
                self.kind = op[len("pick_"):]
                return {"ok": True, "message": "opening", "picker_seq": self.seq}
        self.b = Bridge()
        self.takes_full_paths = True

        def submit(hwnd, text):
            self.typed.append(("typed", text))
            parts = [t for t in text.split('"') if t.strip()] if text.startswith('"') else [text]
            full = all(os.path.isabs(t) for t in parts)
            if os.path.isdir(text) or (len(parts) > 1 and full and not self.takes_full_paths):
                return True  # the picker just goes to that folder / ignores it
            self.d.wins = [w for w in self.d.wins if w["id"] != 700]
            self.b.easy = {"picker": {"state": "done", "kind": self.b.kind, "seq": self.b.seq,
                                      "files": [{"name": os.path.basename(n)} for n in parts]}}
            return True
        self.d.is_file_dialog = lambda hwnd: hwnd == 700
        self.d.file_dialog_submit = submit
        self.d.file_dialog_cancel = lambda hwnd: self.typed.append(("cancel",))
        self.c = Controller(self.d, {"min_seconds_between_actions": 0, "pick_folders": [self.dl]}, sleep=lambda s: None)
        self.c.bridge = self.b

    def tearDown(self):
        self.tmp.cleanup()

    def test_textures_full_quoted_paths(self):
        r = self.c.pick_files("textures", self.hair, all_files=True)
        self.assertTrue(r["ok"], r)
        self.assertEqual([f["name"] for f in r["files"]], ["bob_black.png", "bob_pink_pastel.png"])  # not notes.txt
        real = os.path.realpath(self.hair)
        self.assertEqual(self.typed[1:], [("typed", f'"{os.path.join(real, "bob_black.png")}" '
                                                    f'"{os.path.join(real, "bob_pink_pastel.png")}"')])
        self.assertEqual(len(r["loaded"]), 2)

    def test_textures_fall_back_to_folder_then_names(self):
        self.takes_full_paths = False
        r = self.c.pick_files("textures", self.hair, all_files=True)
        self.assertTrue(r["ok"], r)
        self.assertEqual(self.typed[-2:], [("typed", os.path.realpath(self.hair)),
                                           ("typed", '"bob_black.png" "bob_pink_pastel.png"')])

    def test_an_old_pickers_result_is_not_taken(self):
        self.b.easy = {"picker": {"state": "done", "kind": "textures", "seq": 99, "files": [{"name": "old.png"}]}}
        submit = self.d.file_dialog_submit

        def closes_without_answer(hwnd, text):
            submit(hwnd, text)
            self.b.easy = {"picker": {"state": "done", "kind": "mesh", "seq": self.b.seq, "files": [{"name": "x"}]}}
            return True
        self.d.file_dialog_submit = closes_without_answer
        r = self.c.pick_files("textures", self.hair, ["bob_black.png"])
        self.assertFalse(r["ok"], r)  # a mesh picker's answer isn't the texture picker's
        self.assertEqual(r["loaded"], [])

    def test_one_mesh(self):
        r = self.c.pick_files("mesh", self.hair, ["bob.obj"])
        self.assertTrue(r["ok"], r)
        self.assertEqual(self.typed[1], ("typed", os.path.join(os.path.realpath(self.hair), "bob.obj")))

    def test_only_allowed_folders_and_plain_names(self):
        for folder, files in ((self.elsewhere, ["a.png"]), (os.path.join(self.hair, ".."), ["../../Documents/a.png"]),
                              (self.hair, ["notes.txt"]), (self.hair, ["missing.png"]), (self.hair, ['a" "b.png'])):
            with self.assertRaises(Refused):
                self.c.pick_files("textures", folder, files)
        self.assertEqual(self.typed, [])  # nothing was opened or typed

    def test_picker_that_does_not_take_the_files_is_cancelled(self):
        self.d.file_dialog_submit = lambda hwnd, text: self.typed.append(("typed", text)) or True  # never closes
        with self.assertRaises(Refused):
            self.c.pick_files("textures", self.hair, ["bob_black.png"])
        self.assertIn(("cancel",), self.typed)


class ReadBackTests(unittest.TestCase):
    def test_title_and_description_tolerate_ocr_but_not_another_colour(self):
        from studiocontrol import fillitem
        m = fillitem._set_match
        self.assertEqual(m("Bob Hair (Black)", "Bob Hair (Black)")[0], 2)
        self.assertEqual(m("B0b Hair (Blacк)", "Bob Hair (Black)")[0], 2)
        self.assertEqual(m("Bob Hair (Brown)", "Bob Hair (Black)")[0], 0)
        self.assertEqual(m("Secret Co Messy Wolfcut Hair (Blue)", "Secret Co Messy Wolfcut Hair (Black)")[0], 0)
        self.assertEqual(m("Secret Co Messy Wolfcut H...", "Secret Co Messy Wolfcut Hair (Black)")[0], 1)
        self.assertEqual(m("Soft messy hair for your", "Soft messy hair for your avatar. Made by Secret Co.")[0], 1)
        self.assertEqual(m("12/1000", "Soft messy hair")[0], 0)


class RunAllTests(unittest.TestCase):
    """studioctl run-all, with the server faked."""

    def setUp(self):
        self.calls = []
        self.items = [{"id": "item-1", "title": "A", "status": "Ready"},
                      {"id": "item-2", "title": "B", "status": "Needs fix"},
                      {"id": "item-3", "title": "C", "status": "Ready", "uploaded": True},
                      {"id": "item-4", "title": "D", "status": "Ready"}]
        self.fill = lambda body: {"ok": True, "stage": "uploaded", "message": "ok", "seconds": 40.0,
                                  "steps": ["start", "open"], "step_times": [0.0, 3.2]}
        self.wait_reason = "uploaded"
        self._old = (studioctl.post, studioctl.get_json)

        def post(url, key, path, body, timeout=30):
            self.calls.append((path, body))
            if path == "/fill-item":
                return self.fill(body)
            if path == "/await-upload":
                return {"result": self.wait_reason, "text": "submitted successfully", "waited_s": 1}
            return {"ok": True, "done": 1}
        studioctl.post = post
        studioctl.get_json = lambda url, key, path: {"items": self.items}

    def tearDown(self):
        studioctl.post, studioctl.get_json = self._old

    def run_all(self, **kw):
        a = argparse.Namespace(**{"submit": False, "stop_at_confirm": False, "limit": None, "wait_each": 30, **kw})
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = studioctl.run_all({}, "u", "k", a)
        return code, out.getvalue()

    def test_does_only_ready_items_with_timings(self):
        code, out = self.run_all(submit=True)
        self.assertEqual(code, 0, out)
        fills = [b["title"] for p, b in self.calls if p == "/fill-item"]
        self.assertEqual(fills, ["item-1", "item-4"])
        first = json.loads(out.splitlines()[1])
        self.assertEqual(first["steps"][1], {"t": 3.2, "step": "open"})
        self.assertEqual(first["seconds"], 40.0)

    def test_stops_at_first_problem(self):
        self.fill = lambda body: {"ok": False, "stage": "open", "message": "Stopped", "steps": []}
        code, out = self.run_all(submit=True)
        self.assertEqual(code, 2)
        self.assertEqual(len([1 for p, _ in self.calls if p == "/fill-item"]), 1)

    def test_normal_mode_waits_for_noah_on_the_upload_window(self):
        self.fill = lambda body: {"ok": True, "stage": "filled", "message": "ready", "window": 7, "dialog": 7, "steps": []}
        code, out = self.run_all()
        self.assertEqual(code, 0, out)
        self.assertEqual([b["window"] for p, b in self.calls if p == "/await-upload"], [7, 7])
        self.assertEqual(out.count("marked uploaded"), 2)

    def test_stop_at_confirm_watches_the_upload_window_not_the_question(self):
        self.fill = lambda body: {"ok": True, "stage": "confirm_open", "message": "pay?", "window": 950, "dialog": 7, "steps": []}
        code, out = self.run_all(submit=True, stop_at_confirm=True)
        self.assertEqual(code, 0, out)
        self.assertEqual({b["window"] for p, b in self.calls if p == "/await-upload"}, {7})

    def _fake_easy(self, stages, first="idle"):
        sent = []
        state = {"started": False}
        stages = iter(stages)
        old_post = studioctl.post

        def post(url, key, path, body, timeout=30):
            if path == "/easy":
                sent.append(body)
                if body["op"] == "batch_start":
                    state["started"] = True
                    return {"ok": True, "message": "started", "easy": {"stage": "making"}}
                if not state["started"] and first == "idle":
                    return {"ok": True, "message": "", "easy": {"stage": "idle", "message": ""}}
                state["started"] = True
                return {"ok": True, "message": "", "easy": {"stage": next(stages), "message": "m", "made": 2}}
            return old_post(url, key, path, body, timeout)
        studioctl.post = post  # RunAllTests.tearDown puts the real one back
        return sent

    def _batch(self, conf=None, **kw):
        a = argparse.Namespace(style="Bob", type="ShortMessy", mesh=None, textures=None, files=None, no_pause_fit=False,
                               pause_thumb=False, wait=3600, then="fill", limit=1, restart=False)
        for k, v in kw.items():
            setattr(a, k, v)
        out = io.StringIO()
        with unittest.mock.patch("studioctl.time.sleep"), unittest.mock.patch("studioctl.save_conf"), \
                contextlib.redirect_stdout(out):
            code = studioctl.batch_hair({} if conf is None else conf, "u", "k", a)
        events = [json.loads(x)["event"] for x in out.getvalue().splitlines() if x.startswith("{\"event")]
        return code, out.getvalue(), events

    def test_selftest_passes_field_by_field_and_closes_the_form(self):
        sent = []
        old_post, old_get = studioctl.post, studioctl.get_json

        def get_json(url, key, path):
            if path == "/status":
                return {"plugin": {"copies": 1, "versions": ["1.17"], "warning": None}}
            if path == "/items":
                return {"items": [{"id": "a1", "title": "Bob Hair (Black)", "status": "Ready"}]}
            return old_get(url, key, path)

        def post(url, key, path, body, timeout=30):
            sent.append((path, body))
            if path == "/thumb-info":
                return {"ok": True, "message": "...Framing from this camera: FOV 70: fills 86%, centre off by (0.00, 0.05)"}
            if path == "/fill-item":
                return {"ok": True, "stage": "filled", "dialog": 7, "fields": [
                    {"field": "Asset Type", "want": "Hair", "shows": "Hair", "ok": True},
                    {"field": "Creator", "want": "Secret Co", "shows": "Secret Co", "ok": True}]}
            if path == "/discard":
                return {"ok": True, "closed": True}
            return old_post(url, key, path, body, timeout)
        studioctl.post, studioctl.get_json = post, get_json
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = studioctl.selftest({}, "u", "k", argparse.Namespace(title=None))
        self.assertEqual(code, 0, out.getvalue())
        self.assertIn("RESULT: PASS", out.getvalue())
        self.assertEqual([p for p, _ in sent], ["/thumb-info", "/fill-item", "/discard"])
        self.assertFalse(sent[1][1]["submit"])  # never uploads
        self.assertEqual(sent[2][1], {"window": 7})

    def test_selftest_reports_a_wrong_field(self):

        def get_json(url, key, path):
            if path == "/status":
                return {"plugin": {"copies": 1, "versions": ["1.17"], "warning": None}}
            return {"items": [{"id": "a1", "title": "Bob Hair (Black)", "status": "Ready"}]}

        def post(url, key, path, body, timeout=30):
            if path == "/fill-item":
                return {"ok": False, "stage": "check", "message": "Creator wrong", "dialog": 7, "fields": [
                    {"field": "Creator", "want": "Secret Co", "shows": "Secret Corp", "ok": False}]}
            return {"ok": True, "message": "FOV 70: fills 86%"}
        studioctl.post, studioctl.get_json = post, get_json
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = studioctl.selftest({}, "u", "k", argparse.Namespace(title=None))
        self.assertEqual(code, 2)
        self.assertIn("FAIL    Creator", out.getvalue())
        self.assertIn("RESULT: FAIL", out.getvalue())

    def _selftest(self, fill=None, status=None, refuse=()):
        sent = []

        def get_json(url, key, path):
            if path == "/status":
                return status or {"version": "1.17", "plugin": {"copies": 1, "versions": ["1.17"], "warning": None}}
            if path == "/windows":
                return {"windows": [{"id": 9, "title": "Asset Configuration"}]}
            return {"items": [{"id": "a1", "title": "Bob Hair (Black)", "status": "Ready"}]}

        def post(url, key, path, body, timeout=30):
            sent.append(path)
            if path in refuse:
                raise studioctl.Refused("Noah paused remote control")
            if path == "/fill-item":
                return fill
            if path == "/discard":
                return {"ok": True}
            return {"ok": True, "message": "FOV 70: fills 86%"}
        studioctl.post, studioctl.get_json = post, get_json
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = studioctl.selftest({}, "u", "k", argparse.Namespace(title=None))
        return code, out.getvalue(), sent

    def test_selftest_leaves_a_half_filled_form_alone(self):
        # fill stopped in a list: closing the window would press Escape on an open list
        code, out, sent = self._selftest({"ok": False, "stage": "fill", "message": "couldn't find Hair", "dialog": 7})
        self.assertEqual(code, 2)
        self.assertNotIn("/discard", sent)
        self.assertIn("close the form by hand", out)
        self.assertIn("RESULT: FAIL", out)

    def test_selftest_closes_the_form_after_a_failed_check(self):
        code, out, sent = self._selftest({"ok": False, "stage": "check", "message": "Title wrong"})
        self.assertEqual(code, 2)
        self.assertIn("/discard", sent)  # lists are closed by then; window found by title

    def test_selftest_never_opened_form_is_not_closed(self):
        code, out, sent = self._selftest({"ok": False, "stage": "open", "message": "didn't open"})
        self.assertNotIn("/discard", sent)
        self.assertIn("the form never opened", out)

    def test_selftest_prints_a_result_when_a_step_is_refused(self):
        code, out, sent = self._selftest(None, refuse=("/thumb-info", "/fill-item"))
        self.assertEqual(code, 2)
        self.assertNotIn("/discard", sent)
        self.assertTrue(out.rstrip().endswith("RESULT: FAIL"), out)

    def test_selftest_fails_an_old_plugin(self):
        ok_fill = {"ok": True, "stage": "filled", "dialog": 7, "fields": []}
        code, out, _ = self._selftest(ok_fill, status={"version": "1.17", "plugin": {"copies": 1, "versions": ["1.16"]}})
        self.assertEqual(code, 2)
        self.assertIn("Install / update Studio plugin", out)
        code, out, _ = self._selftest(ok_fill, status={"version": "dev", "plugin": {"copies": 1, "versions": ["1.16"]}})
        self.assertEqual(code, 0, out)

    def test_batch_hair_waits_at_the_fit_then_hands_over(self):
        sent = self._fake_easy(["making", "awaiting_fit", "awaiting_fit", "fitting", "done"])
        code, out, events = self._batch()
        self.assertEqual(code, 0, out)
        start = [b for b in sent if b["op"] == "batch_start"][0]
        self.assertEqual(start["args"], {"style": "Bob", "hair_type": "ShortMessy", "pause_fit": True, "pause_thumb": False,
                                         "restart": False})
        self.assertEqual(events, ["started", "making", "awaiting_fit", "fitting", "done"])
        self.assertTrue([1 for p, _ in self.calls if p == "/fill-item"])  # then run-all

    def _fake_textures(self, listed=False, lose_once=False):
        """/easy as _fake_easy, plus /pick; batch_status lists textures when `listed`; batch_start
        says "No textures" once when `lose_once` (the plugin reloaded and lost the files)."""
        sent = self._fake_easy(["awaiting_fit", "fitting", "done"])
        inner = studioctl.post
        picks = []
        state = {"lost": lose_once}

        def post(url, key, path, body, timeout=30):
            if path == "/pick":
                picks.append(body)
                return {"ok": True, "loaded": ["black.png", "pink.png"]}
            if path == "/easy" and body["op"] == "batch_status" and not any(b["op"] == "batch_start" for b in sent):
                sent.append(body)
                return {"ok": True, "easy": {"stage": "idle", "textures": [{"color": "Black"}] if listed else []}}
            if path == "/easy" and body["op"] == "batch_start" and state["lost"]:
                state["lost"] = False
                sent.append(body)
                return {"ok": False, "message": "No textures yet (Studio only keeps picked files until the plugin reloads)."}
            return inner(url, key, path, body, timeout)
        studioctl.post = post
        return sent, picks

    def test_batch_hair_without_textures_reloads_the_last_folder(self):
        sent, picks = self._fake_textures()
        conf = {"last_textures": "C:\\Users\\Noah\\Downloads\\bob", "last_texture_files": None}
        code, out, events = self._batch(conf=conf, then="stop")
        self.assertEqual(code, 0, out)
        self.assertEqual(picks, [{"kind": "textures", "folder": "C:\\Users\\Noah\\Downloads\\bob", "files": [], "all": True}])
        self.assertEqual(events[:2], ["textures_reloaded", "started"])

    def test_batch_hair_keeps_textures_the_plugin_still_has(self):
        sent, picks = self._fake_textures(listed=True)
        code, out, events = self._batch(conf={"last_textures": "C:\\x"}, then="stop")
        self.assertEqual(code, 0, out)
        self.assertEqual(picks, [])

    def test_batch_hair_reloads_and_retries_when_the_plugin_lost_its_files(self):
        sent, picks = self._fake_textures(listed=True, lose_once=True)
        conf = {"last_textures": "C:\\x", "last_texture_files": "black.png,pink.png"}
        code, out, events = self._batch(conf=conf, then="stop")
        self.assertEqual(code, 0, out)
        self.assertEqual(picks[0]["files"], ["black.png", "pink.png"])
        self.assertEqual(events[:3], ["started", "textures_reloaded", "started"])

    def test_batch_hair_remembers_a_folder_that_worked(self):
        self._fake_textures()
        conf = {}
        code, out, events = self._batch(conf=conf, textures="C:\\t", files="a.png", then="stop")
        self.assertEqual(code, 0, out)
        self.assertEqual((conf["last_textures"], conf["last_texture_files"]), ("C:\\t", "a.png"))

    def test_batch_hair_reports_a_resize(self):
        self._fake_easy(["awaiting_fit", "done"])
        inner = studioctl.post

        def post(url, key, path, body, timeout=30):
            r = inner(url, key, path, body, timeout)
            if path == "/easy" and r.get("easy", {}).get("stage") in ("awaiting_fit", "done"):
                r["easy"]["fit"] = {"resized": True, "size_before": [1.75, 0.656, 1.499], "size_after": [2.146, 0.805, 1.838]}
            return r
        studioctl.post = post
        code, out, events = self._batch(then="stop")
        self.assertIn("SIZE CHANGED", out)

    def test_batch_hair_follows_a_run_already_waiting_instead_of_restarting(self):
        sent = self._fake_easy(["awaiting_thumb", "awaiting_thumb", "awaiting_thumb", "done"], first="busy")
        code, out, events = self._batch(then="stop")
        self.assertEqual(code, 0, out)
        self.assertFalse([b for b in sent if b["op"] == "batch_start"])  # never started over
        self.assertEqual(events, ["attached", "awaiting_thumb", "done"])

    def test_batch_hair_restart_starts_over_a_waiting_run(self):
        sent = self._fake_easy(["awaiting_fit", "making", "done"], first="busy")
        code, out, events = self._batch(then="stop", restart=True)
        self.assertEqual(code, 0, out)
        self.assertEqual([b["args"]["restart"] for b in sent if b["op"] == "batch_start"], [True])

    def test_batch_hair_restart_follows_a_run_that_is_still_making(self):
        sent = self._fake_easy(["making", "making", "done"], first="busy")
        code, out, events = self._batch(then="stop", restart=True)
        self.assertEqual(code, 0, out)
        self.assertFalse([b for b in sent if b["op"] == "batch_start"])
        self.assertEqual(events[0], "attached")

    def test_batch_hair_for_another_hair_while_one_is_making_stops(self):
        sent = self._fake_easy(["making"], first="busy")
        code, out, events = self._batch(then="stop", restart=True, textures="C:\\x")
        self.assertEqual(code, 2)
        self.assertIn("already going", out)
        self.assertFalse([b for b in sent if b["op"] == "batch_start"])
        self.assertFalse([1 for p, _ in self.calls if p == "/fill-item"])

    def test_batch_hair_for_another_hair_while_one_waits_stops(self):
        sent = self._fake_easy(["awaiting_fit"], first="busy")
        code, out, events = self._batch(then="stop", textures="C:\\x")
        self.assertEqual(code, 2)
        self.assertIn("already waiting for Noah", out)
        self.assertFalse([b for b in sent if b["op"] == "batch_start"])

    def test_window_closed_without_success_stops(self):
        self.fill = lambda body: {"ok": True, "stage": "filled", "message": "ready", "window": 7, "dialog": 7, "steps": []}
        self.wait_reason = "closed"
        code, out = self.run_all()
        self.assertEqual(code, 2)
        self.assertEqual(len([1 for p, _ in self.calls if p == "/fill-item"]), 1)
        self.assertIn("closed without a success message", out)


class EndToEndTests(unittest.TestCase):
    """Real HTTP server + the real studioctl client."""

    def setUp(self):
        self.d = FakeDriver()
        self.tmp = tempfile.TemporaryDirectory()
        self.c = Controller(self.d, {"min_seconds_between_actions": 0}, state_dir=self.tmp.name)
        self.key = "k" * 40
        self.view = "v" * 24
        self.httpd = serve(self.c, self.key, "127.0.0.1", 0, self.view)
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()
        self.url = f"http://127.0.0.1:{self.httpd.server_address[1]}"
        self.home = tempfile.TemporaryDirectory()
        studioctl.CONF = os.path.join(self.home.name, "conf.json")
        studioctl.SHOTS = os.path.join(self.home.name, "shots")

    def tearDown(self):
        self.httpd.shutdown()
        self.httpd.server_close()
        self.tmp.cleanup()
        self.home.cleanup()

    def run_cli(self, *args):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = studioctl.main(list(args))
        return code, out.getvalue()

    def test_learn_and_fit_view_through_a_simulated_plugin(self):
        """The plugin answers learn_hairs at once and reports the result in later syncs."""
        b = bridge_mod.Bridge()
        self.c.bridge = b
        stop = threading.Event()
        seen = []

        def plugin():
            job = None
            while not stop.is_set():
                out = b.sync({"items": [], "ops": ["learn_hairs", "fit_view"], "instance": "p1", "plugin_version": "dev",
                              "learn": job})
                for cmd in out["commands"]:
                    seen.append((cmd["op"], cmd.get("args")))
                    if cmd["op"] == "learn_hairs":
                        job = {"seq": 1, "state": "running", "done": 0, "total": 2}
                        b.result({"id": cmd["id"], "ok": True, "message": "Measuring 2 hair(s)", "learn_seq": 1})
                    elif cmd["op"] == "fit_view":
                        b.result({"id": cmd["id"], "ok": True, "message": "The 3D view shows the dummy's head from the side"})
                if job and job["state"] == "running":
                    job = {"seq": 1, "state": "done", "done": 2, "total": 2, "message": "Wolfcut: 3 hair(s). Left out: 7",
                           "data": {"profile": {"n": 3, "dropped_ids": [7]}}}
                time.sleep(0.05)
        t = threading.Thread(target=plugin, daemon=True)
        t.start()
        try:
            self.run_cli("setup", self.url, self.key)
            code, out = self.run_cli("learn", "--type", "Wolfcut", "123456", "https://www.roblox.com/catalog/234567/x", "--json")
            self.assertEqual(code, 0, out)
            self.assertIn('"dropped_ids"', out)
            code, out = self.run_cli("fit-view", "--angle", "side")
            self.assertEqual(code, 0, out)
            self.assertIn("from the side", out)
        finally:
            stop.set()
            t.join(2)
        self.assertEqual(seen[0], ("learn_hairs", {"action": "learn", "hair_type": "Wolfcut", "ids": [123456, 234567]}))
        self.assertEqual(seen[1], ("fit_view", {"angle": "side"}))

    def test_wrong_key_rejected(self):
        with self.assertRaises(SystemExit) as e:
            studioctl.call(self.url, "wrong", "GET", "/status")
        self.assertIn("Wrong key", str(e.exception))

    def test_client_download(self):
        _, _, body = studioctl.call(self.url, self.key, "GET", "/client")
        self.assertIn(b"studioctl", body)

    def test_studioctl_updates_itself_from_the_pc(self):
        old = os.path.join(self.home.name, "studioctl.py")
        with open(old, "w") as f:
            f.write("# an older studioctl\n")
        real_file = studioctl.__file__
        studioctl.__file__ = old
        studioctl._update_checked = False
        try:
            with contextlib.redirect_stderr(io.StringIO()) as err:
                studioctl.call(self.url, self.key, "GET", "/status")
        finally:
            studioctl.__file__ = real_file
        with open(old, "rb") as a, open(real_file, "rb") as b:
            self.assertEqual(a.read(), b.read())
        self.assertIn("updated itself", err.getvalue())

    def test_status_says_version(self):
        st, headers, body = studioctl.call(self.url, self.key, "GET", "/status")
        self.assertIn("version", json.loads(body))
        self.assertTrue(headers.get("X-Studioctl-Sha256"))

    def test_full_flow(self):
        code, out = self.run_cli("setup", self.url, self.key)
        self.assertEqual(code, 0)
        self.assertIn("Connected", out)
        code, out = self.run_cli("windows")
        self.assertIn("Save to Roblox", out)
        code, out = self.run_cli("shot", "--window", str(DIALOG))
        self.assertEqual(code, 0)
        path = out.splitlines()[0]
        self.assertTrue(os.path.exists(path))
        self.d.elements[(600, 260)] = [("Title", "Edit")]
        code, out = self.run_cli("click", "100", "60")  # window remembered from the shot
        self.assertEqual(code, 0)
        self.assertIn('"Title"', out)
        self.assertEqual(clicks(self.d)[-1], ("click", 600, 260, "left", False))
        self.assertEqual(self.run_cli("type", "Wolfcut Black")[0], 0)
        self.assertEqual(self.run_cli("key", "tab")[0], 0)
        # Safety refusals come back as exit code 2 with the reason
        code, out = self.run_cli("key", "enter")
        self.assertEqual(code, 2)
        self.assertIn("REFUSED", out)
        self.d.elements[(900, 750)] = [("Submit", "Button")]
        code, out = self.run_cli("click", "400", "550")
        self.assertEqual(code, 2)
        self.assertIn("never click", out)
        self.assertNotIn(("click", 900, 750, "left", False), clicks(self.d))
        code, out = self.run_cli("list")
        self.assertEqual(code, 2)  # not loaded yet
        code, out = self.run_cli("status")
        self.assertIn('"paused": false', out)
        self.assertIn('"mode": "normal"', out)

    def test_live_view_for_noah(self):
        def get(path, method="GET", headers=None):
            req = urllib.request.Request(self.url + path, method=method, headers=headers or {}, data=b"" if method == "POST" else None)
            try:
                with urllib.request.urlopen(req, timeout=5) as r:
                    return r.status, r.headers.get("Content-Type"), r.read()
            except urllib.error.HTTPError as e:
                return e.code, None, e.read()
        self.assertEqual(get("/live")[0], 401)
        self.assertEqual(get("/live?k=" + self.key)[0], 401)  # Grok Bot's key doesn't open it
        st, ctype, body = get("/live?k=" + self.view)
        self.assertEqual(st, 200)
        self.assertIn(b"STOP", body)
        st, ctype, body = get("/live/frame.jpg?k=" + self.view)
        self.assertEqual((st, ctype), (200, "image/jpeg"))
        st, _, body = get("/live/status?k=" + self.view)
        self.assertEqual(json.loads(body)["mode"], "normal")
        self.assertEqual(get("/status", headers={"Authorization": "Bearer " + self.view})[0], 401)  # view key can't control
        get("/live/stop?k=" + self.view, "POST")
        self.assertTrue(self.c.paused)

    def test_no_remote_way_to_full_access(self):
        for path in ("/full", "/mode", "/full_access", "/enable_full"):
            with self.assertRaises(studioctl.Refused):
                studioctl.call(self.url, self.key, "POST", path, {"typed": "FULL ACCESS", "minutes": 60})
        self.assertEqual(self.c.mode, "normal")

    def test_batch_select_text_via_cli(self):
        self.run_cli("setup", self.url, self.key)
        self.run_cli("shot", "--window", str(DIALOG))
        self.d.uia_lists["Creator"] = ["Secret Co"]
        self.d.window_els = [{"type": "Text", "name": "Item type", "rect": [520, 220, 580, 240]}]
        steps = os.path.join(self.home.name, "steps.json")
        with open(steps, "w") as f:
            json.dump([{"action": "click", "x": 100, "y": 60}, {"action": "type", "text": "Wolfcut Black"},
                       {"action": "select", "label": "Creator", "option": "Secret Co"}], f)
        code, out = self.run_cli("batch", steps)
        self.assertEqual(code, 0, out)
        self.assertIn("step  3 select  ok Secret Co", out)
        png = [line for line in out.splitlines() if line.endswith(".jpg")][0]
        self.assertTrue(os.path.exists(png))
        code, out = self.run_cli("select", "Creator", "Secret Co")
        self.assertIn('selected "Secret Co" (uia)', out)
        code, out = self.run_cli("text")
        self.assertIn("'Item type'", out)
        with open(steps, "w") as f:
            json.dump([{"action": "key", "key": "enter"}], f)
        code, out = self.run_cli("batch", steps)
        self.assertEqual(code, 2)
        self.assertIn("STOPPED", out)


class BundleTests(unittest.TestCase):
    def setUp(self):
        from studiocontrol import bundle
        self.bundle = bundle
        self.tmp = tempfile.TemporaryDirectory()
        self.env = {"LOCALAPPDATA": self.tmp.name}
        self.src = os.path.join(self.tmp.name, "plugin.rbxmx")
        with open(self.src, "w") as f:
            f.write("<roblox>v1</roblox>")

    def tearDown(self):
        self.tmp.cleanup()

    def test_installs_then_current_then_updates(self):
        st, msg = self.bundle.install_plugin(self.env, self.src)
        self.assertEqual(st, "installed")
        dst = os.path.join(self.tmp.name, "Roblox", "Plugins", "SecretCoUGCSetup.rbxmx")
        self.assertTrue(os.path.exists(dst))
        self.assertEqual(self.bundle.install_plugin(self.env, self.src)[0], "current")
        with open(self.src, "w") as f:
            f.write("<roblox>v2</roblox>")
        self.assertEqual(self.bundle.install_plugin(self.env, self.src)[0], "updated")
        with open(dst) as f:
            self.assertEqual(f.read(), "<roblox>v2</roblox>")

    def test_other_copies_reported_not_deleted(self):
        folder = os.path.join(self.tmp.name, "Roblox", "Plugins")
        os.makedirs(folder)
        other = os.path.join(folder, "SecretCoUGCSetup (1).rbxmx")
        open(other, "w").close()
        st, msg = self.bundle.install_plugin(self.env, self.src)
        self.assertIn("SecretCoUGCSetup (1).rbxmx", msg)
        self.assertTrue(os.path.exists(other))

    def test_prompt_filled_in(self):
        text = self.bundle.grok_prompt("http://100.1.2.3:8765", "SECRETKEY123")
        self.assertIn("http://100.1.2.3:8765/client", text)
        self.assertIn("setup http://100.1.2.3:8765 SECRETKEY123", text)
        self.assertNotIn("ADDRESS", text)
        self.assertNotIn("Fill in", text)  # the note for Noah above the line is left out

    def test_exe_keeps_settings_in_appdata(self):
        sys.frozen = True
        try:
            d = self.bundle.data_dir(self.env)
        finally:
            del sys.frozen
        self.assertEqual(d, os.path.join(self.tmp.name, "SecretCoStudioControl"))
        self.assertTrue(os.path.isdir(d))
        self.assertEqual(self.bundle.data_dir(self.env), self.bundle.SOURCE_ROOT)  # from source: this folder


    def test_claude_code_folder(self):
        folder = os.path.join(self.tmp.name, "SecretCo AI")
        exe = os.path.join(self.tmp.name, "studioctl.exe")
        with open(exe, "wb") as f:
            f.write(b"MZ v1")
        folder2, notes = self.bundle.setup_claude_code("http://127.0.0.1:8765/", "K1", folder, exe)
        self.assertEqual(folder2, folder)
        with open(os.path.join(folder, "studioctl.json")) as f:
            self.assertEqual(json.load(f), {"url": "http://127.0.0.1:8765", "key": "K1"})
        with open(os.path.join(folder, "CLAUDE.md"), encoding="utf-8") as f:
            guide = f.read()
        self.assertIn("./studioctl.exe", guide)
        self.assertIn("Never touch Studio Control itself", guide)
        with open(os.path.join(folder, ".claude", "settings.json")) as f:
            perms = json.load(f)["permissions"]
        self.assertIn("Bash(./studioctl.exe *)", perms["allow"])
        self.assertIn("Edit(~/AppData/Local/SecretCoStudioControl/**)", perms["deny"])
        self.assertTrue(os.path.isdir(os.path.join(folder, "shots")))
        self.assertIn("studioctl.exe updated", notes)
        # running again changes nothing; a new key and a new exe are picked up
        self.assertEqual(self.bundle.setup_claude_code("http://127.0.0.1:8765", "K1", folder, exe)[1], [])
        with open(exe, "wb") as f:
            f.write(b"MZ v2")
        notes = self.bundle.setup_claude_code("http://127.0.0.1:8765", "K2", folder, exe)[1]
        self.assertEqual(notes, ["studioctl.exe updated", "address/key saved"])
        with open(os.path.join(folder, "studioctl.exe"), "rb") as f:
            self.assertEqual(f.read(), b"MZ v2")

    def test_studioctl_reads_settings_next_to_it(self):
        # the same file studioctl.py looks for beside itself (studioctl.exe in the Claude Code folder)
        self.assertTrue(studioctl._LOCAL_CONF.endswith("studioctl.json"))
        self.assertEqual(os.path.dirname(studioctl._LOCAL_CONF), studioctl.HOME_DIR)


if __name__ == "__main__":
    unittest.main()
