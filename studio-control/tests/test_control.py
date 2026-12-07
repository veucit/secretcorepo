"""Tests for Studio Control: the safety rules, the HTTP server and the studioctl client,
end to end, against a fake Windows driver. Run: python -m unittest discover -s tests -t ."""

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
from studiocontrol.server import Controller, Refused, serve  # noqa: E402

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
        self.popups = []
        self.actions = []
        self.elements = {}  # (x, y) -> chain
        self.other_on_top = set()  # screen points covered by a non-Studio window

    def studio_windows(self):
        return [dict(w) for w in self.wins]

    def capture(self, rect, max_width):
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

    def focus(self, wid):
        self.actions.append(("focus", wid))
        return True

    def popup_texts(self):
        return [w["title"] for w in self.wins] + self.popups

    def click(self, x, y, button, double):
        self.actions.append(("click", x, y, button, double))

    def scroll(self, x, y, clicks):
        self.actions.append(("scroll", x, y, clicks))

    def paste(self, text):
        self.actions.append(("paste", text))

    def press(self, key):
        self.actions.append(("key", key))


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
        self.assertEqual(self.d.actions[-1], ("click", 200, 100, "left", False))

    def test_refuses_submit(self):
        self.c.screenshot(DIALOG, 1600)
        self.d.elements[(900, 750)] = [("Submit", "Button")]
        with self.assertRaises(Refused) as e:
            self.c.click(DIALOG, 400, 550)
        self.assertIn("never click", str(e.exception))
        self.assertEqual(self.d.actions, [])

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
        self.assertEqual(self.d.actions, [])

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
        self.assertEqual(self.d.actions[-1], ("click", 600, 260, "left", False))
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
        self.assertNotIn(("click", 900, 750, "left", False), self.d.actions)
        code, out = self.run_cli("list")
        self.assertEqual(code, 2)  # not loaded yet
        code, out = self.run_cli("status")
        self.assertIn('"paused": false', out)


if __name__ == "__main__":
    unittest.main()
