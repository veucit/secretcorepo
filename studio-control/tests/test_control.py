"""Tests for Studio Control: the safety rules, the HTTP server and the studioctl client,
end to end, against a fake Windows driver. Run: python -m unittest discover -s tests -t ."""

import base64
import contextlib
import io
import json
import os
import sys
import tempfile
import threading
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT)
sys.path.insert(0, os.path.join(ROOT, "client"))

import studioctl  # noqa: E402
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

    def capture(self, window_id, rect, max_width):
        self.actions.append(("capture", window_id))
        w = rect[2] - rect[0]
        scale = min(1.0, max_width / w)
        return b"\x89PNG fake", scale

    def root_at(self, x, y):
        if (x, y) in self.other_on_top:
            return {"id": OTHER, "title": "Discord", "rect": [0, 0, 3000, 3000], "studio": False}
        for w in reversed(self.wins):
            if P.inside((x, y), w["rect"]):
                return {"id": w["id"], "title": w["title"], "rect": w["rect"], "studio": True}
        return None

    def element_chain(self, x, y):
        return self.elements.get((x, y), [("", "Pane")])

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

    def click(self, x, y, button, double):
        self.actions.append(("click", x, y, button, double))

    def scroll(self, x, y, clicks):
        self.actions.append(("scroll", x, y, clicks))

    def paste(self, text):
        self.actions.append(("paste", text))

    def press(self, key):
        self.actions.append(("key", key))


def clicks(d):
    return [a for a in d.actions if a[0] == "click"]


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
        for k in ("tab", "Shift+Tab", "ESC", "ctrl+a", "f2", "backspace", "ctrl+z"):
            self.assertTrue(P.key_allowed(k), k)
        for k in ("delete", "del", "enter", "return", "space", "ctrl+enter", "alt+f4", "ctrl+v", "win+r", "ctrl+shift+esc", "ctrl+s"):
            self.assertFalse(P.key_allowed(k), k)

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
        self.assertIn(("capture", DIALOG), self.d.actions)  # window capture, not the screen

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
        self.assertTrue(base64.b64decode(r["screenshot"]["png_base64"]).startswith(b"\x89PNG"))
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
        self.assertIn(("key", "escape"), self.d.actions)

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


class EndToEndTests(unittest.TestCase):
    """Real HTTP server + the real studioctl client."""

    def setUp(self):
        self.d = FakeDriver()
        self.tmp = tempfile.TemporaryDirectory()
        self.c = Controller(self.d, {"min_seconds_between_actions": 0}, state_dir=self.tmp.name)
        self.key = "k" * 40
        self.httpd = serve(self.c, self.key, "127.0.0.1", 0)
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

    def test_wrong_key_rejected(self):
        with self.assertRaises(SystemExit) as e:
            studioctl.call(self.url, "wrong", "GET", "/status")
        self.assertIn("Wrong key", str(e.exception))

    def test_client_download(self):
        _, _, body = studioctl.call(self.url, self.key, "GET", "/client")
        self.assertIn(b"studioctl", body)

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
        png = [line for line in out.splitlines() if line.endswith(".png")][0]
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


if __name__ == "__main__":
    unittest.main()
