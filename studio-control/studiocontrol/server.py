"""The control server: a tiny HTTP API that the remote AI (Grok Bot) calls.

Every request needs the secret key ("Authorization: Bearer <key>"). Every action is checked by
Controller before anything happens on screen, and logged.

  GET  /status                      paused/locked state, Studio windows, the rules
  GET  /windows                     Studio's windows (id, title, rect, in front)
  GET  /screenshot?window=ID&max_width=1600   PNG of that Studio window
  POST /focus     {"window": ID}
  POST /click     {"window": ID, "x": .., "y": .., "button": "left"|"right", "double": false}
  POST /scroll    {"window": ID, "x": .., "y": .., "clicks": -3}
  POST /type      {"text": "..."}       (pasted into the focused Studio box)
  POST /key       {"key": "tab"}        (only harmless keys - never Enter or Space)
  GET  /client                       studioctl.py (the command-line tool for the AI's computer)
  GET  /list                         the upload list Noah loaded (titles, descriptions...)
  POST /done      {"title": "..."}       mark an item as handled

x/y are pixels in the latest screenshot of that window (the server undoes any shrinking).

The driver does the real screen work (driver_windows.py; a fake one in tests):
  studio_windows() -> [{"id", "title", "rect", "foreground"}]
  capture(rect, max_width) -> (png_bytes, scale)        scale = screenshot px / screen px
  root_at(x, y) -> {"id", "title", "rect", "studio": bool} | None
  element_chain(x, y) -> [(name, control_type), ...] | None
  studio_in_front() -> bool
  focus(window_id) -> bool
  popup_texts() -> [str]       titles/texts of Studio's pop-up windows
  click(x, y, button, double); scroll(x, y, clicks); paste(text); press(key)
"""

import hmac
import json
import logging
import os
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

from . import policy as P

log = logging.getLogger("studiocontrol")


class Refused(Exception):
    def __init__(self, message, status=409):
        super().__init__(message)
        self.status = status


class Controller:
    def __init__(self, driver, settings=None, state_dir=None, on_event=None, clock=time.monotonic):
        s = settings or {}
        self.d = driver
        self.policy = P.Policy(s.get("blocked_click_words"), s.get("lock_words"), s.get("blocked_exact_names"))
        self.min_gap = float(s.get("min_seconds_between_actions", 0.15))
        self.max_per_minute = int(s.get("max_actions_per_minute", 90))
        self.state_dir = state_dir
        self.on_event = on_event or (lambda text: None)
        self.clock = clock
        self.paused = False
        self.locked = None  # reason text while a payment window was seen
        self.shots = {}  # window id -> (scale, rect) of the latest screenshot
        self.zones = self._load_json("zones.json", [])
        self.done = set(self._load_json("done.json", []))
        self._recent = []
        self._lock = threading.Lock()

    # files ----------------------------------------------------------------------------------
    def _path(self, name):
        return os.path.join(self.state_dir, name) if self.state_dir else None

    def _load_json(self, name, default):
        p = self._path(name)
        if p and os.path.exists(p):
            try:
                with open(p, "r", encoding="utf-8") as f:
                    return json.load(f)
            except (OSError, ValueError):
                return default
        return default

    def _save_json(self, name, data):
        p = self._path(name)
        if p:
            with open(p, "w", encoding="utf-8") as f:
                json.dump(data, f, indent=2)

    # Noah's controls (console / hotkeys) ----------------------------------------------------
    def set_paused(self, paused):
        self.paused = paused
        if not paused:
            self.locked = None
        self.on_event("PAUSED - the AI can't do anything" if paused else "Resumed - the AI can control Studio again")

    def add_zone(self, x, y, size=70):
        root = self.d.root_at(x, y)
        if not root or not root["studio"]:
            return "That spot isn't on a Roblox Studio window - hover over the button you want blocked."
        left, top = root["rect"][0], root["rect"][1]
        z = {"title": root["title"], "dx": x - left - size // 2, "dy": y - top - size // 2, "w": size, "h": size}
        self.zones.append(z)
        self._save_json("zones.json", self.zones)
        return f"No-click zone added on \"{root['title']}\" ({len(self.zones)} zones in total)."

    def clear_zones(self):
        self.zones = []
        self._save_json("zones.json", self.zones)

    def load_list(self, text):
        data = json.loads(text)
        if not isinstance(data, dict) or data.get("format") != "secretco-upload-queue":
            raise ValueError("That isn't the plugin's upload list. In Studio click 'Copy list for the helper' first.")
        self._save_json("upload_list.json", data)
        return len(data.get("items") or [])

    # checks -----------------------------------------------------------------------------------
    def _guard(self, action):
        if self.paused:
            raise Refused("Noah has paused remote control. Wait for him to resume it.", 423)
        hit = self.policy.lock_text(self.d.popup_texts())
        if hit:
            self.locked = hit
            self.on_event(f"LOCKED: a payment-looking window is open (\"{hit[:80]}\"). Press the resume hotkey when it's dealt with.")
        if self.locked:
            raise Refused(f"A purchase/payment window is showing (\"{self.locked[:80]}\"). I'm locked until Noah deals with it and resumes me. Ask Noah.", 423)
        now = self.clock()
        self._recent = [t for t in self._recent if now - t < 60]
        if len(self._recent) >= self.max_per_minute:
            raise Refused("Too many actions this minute - slow down.", 429)
        if self._recent and now - self._recent[-1] < self.min_gap:
            raise Refused("Too fast - wait a moment between actions.", 429)
        self._recent.append(now)

    def _window(self, wid):
        for w in self.d.studio_windows():
            if w["id"] == wid:
                return w
        raise Refused("That window isn't open any more. Call /windows (or take a new screenshot).", 404)

    def _screen_point(self, wid, x, y):
        w = self._window(wid)
        shot = self.shots.get(wid)
        if not shot:
            raise Refused("Take a screenshot of this window first, so we agree on coordinates.")
        scale, rect = shot
        if (rect[2] - rect[0], rect[3] - rect[1]) != (w["rect"][2] - w["rect"][0], w["rect"][3] - w["rect"][1]):
            raise Refused("The window changed size since your screenshot. Take a new screenshot.")
        sx = w["rect"][0] + round(float(x) / scale)
        sy = w["rect"][1] + round(float(y) / scale)
        if not P.inside((sx, sy), w["rect"]):
            raise Refused("That spot is outside the window.")
        return sx, sy

    def _check_point(self, sx, sy):
        root = self.d.root_at(sx, sy)
        if not root or not root["studio"]:
            raise Refused("Something other than Roblox Studio is on top at that spot. I only click Studio.")
        z = P.in_zone((sx, sy), root["title"], root["rect"], self.zones)
        if z:
            raise Refused("That spot is in a no-click zone Noah marked (e.g. Submit). Noah clicks that himself.")
        chain = self.d.element_chain(sx, sy) or []
        bad = self.policy.blocked_click(chain)
        if bad:
            raise Refused(f"That's \"{bad[:60]}\" - I never click submit/upload/buy/pay/confirm/publish/OK/save/delete buttons. Tell Noah it's ready for him to check and click.")
        return chain[0][0] if chain else None

    # actions ------------------------------------------------------------------------------------
    def status(self):
        return {
            "paused": self.paused,
            "locked": self.locked,
            "studio_in_front": self.d.studio_in_front(),
            "windows": self.d.studio_windows(),
            "allowed_keys": sorted(P.ALLOWED_KEYS),
            "never_clicks": self.policy.click_words + sorted(self.policy.exact),
            "no_click_zones": len(self.zones),
            "rules": "Only Roblox Studio. Never Submit/Upload/Buy/Pay/Confirm/Publish/OK/Save/Delete, never Enter/Space/Delete keys, never prices or sales, never delete anything. Fill the form, then stop and tell Noah it's ready for him to check and submit. Stop and ask Noah at any payment, error or anything unexpected.",
        }

    def windows(self):
        return self.d.studio_windows()

    def screenshot(self, wid, max_width=1600):
        with self._lock:
            if self.paused:
                raise Refused("Noah has paused remote control.", 423)
            w = self._window(wid)
            png, scale = self.d.capture(w["rect"], max(320, min(int(max_width), 4000)))
            self.shots[wid] = (scale, tuple(w["rect"]))
            return png, scale, w

    def focus(self, wid):
        with self._lock:
            self._guard("focus")
            self._window(wid)
            ok = self.d.focus(wid)
            self.on_event(f"focus window {wid}: {'ok' if ok else 'failed'}")
            return {"ok": bool(ok)}

    def click(self, wid, x, y, button="left", double=False):
        if button not in ("left", "right"):
            raise Refused("button must be left or right.", 400)
        with self._lock:
            self._guard("click")
            sx, sy = self._screen_point(wid, x, y)
            name = self._check_point(sx, sy)
            self.d.click(sx, sy, button, bool(double))
            self.on_event(f"{'double-' if double else ''}{button} click at ({x},{y}) in window {wid}" + (f" on \"{name}\"" if name else ""))
            return {"ok": True, "clicked": name}

    def scroll(self, wid, x, y, clicks):
        clicks = max(-20, min(20, int(clicks)))
        with self._lock:
            self._guard("scroll")
            sx, sy = self._screen_point(wid, x, y)
            root = self.d.root_at(sx, sy)
            if not root or not root["studio"]:
                raise Refused("Something other than Roblox Studio is on top at that spot.")
            self.d.scroll(sx, sy, clicks)
            self.on_event(f"scroll {clicks} at ({x},{y}) in window {wid}")
            return {"ok": True}

    def type_text(self, text):
        if not isinstance(text, str) or not text:
            raise Refused("Nothing to type.", 400)
        if len(text) > P.MAX_TEXT:
            raise Refused(f"Text too long (max {P.MAX_TEXT} characters).", 400)
        with self._lock:
            self._guard("type")
            if not self.d.studio_in_front():
                raise Refused("Roblox Studio isn't the window in front, so I won't type. Click inside Studio first.")
            self.d.paste(text)
            preview = text.replace("\n", " ")[:50]
            self.on_event(f"typed \"{preview}\"" + ("…" if len(text) > 50 else ""))
            return {"ok": True}

    def key(self, key):
        k = P.normalize_key(key)
        if k not in P.ALLOWED_KEYS:
            raise Refused(f"Key \"{key}\" isn't allowed. Allowed: {', '.join(sorted(P.ALLOWED_KEYS))}. (Never Enter or Space.)", 400)
        with self._lock:
            self._guard("key")
            if not self.d.studio_in_front():
                raise Refused("Roblox Studio isn't the window in front, so I won't press keys.")
            self.d.press(k)
            self.on_event(f"key {k}")
            return {"ok": True}

    def upload_list(self):
        data = self._load_json("upload_list.json", None)
        if not data:
            raise Refused("Noah hasn't loaded the upload list yet (plugin: 'Copy list for the helper', then 'list' in the control window).", 404)
        items = []
        for it in data.get("items") or []:
            items.append({
                "title": it.get("title"),
                "description": it.get("description"),
                "category": it.get("category"),
                "creator": it.get("creator"),
                "done": (it.get("title") or "").strip().lower() in self.done,
            })
        return {"group": data.get("group"), "items": items, "note": "Prices are not yours to set. Never set prices or put anything on sale."}

    def mark_done(self, title):
        t = (title or "").strip().lower()
        if not t:
            raise Refused("Give the item's title.", 400)
        self.done.add(t)
        self._save_json("done.json", sorted(self.done))
        self.on_event(f"marked done: {title}")
        return {"ok": True, "done": len(self.done)}


CLIENT_PATH = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "client", "studioctl.py")


def make_handler(controller, token):
    token_b = token.encode()

    class Handler(BaseHTTPRequestHandler):
        server_version = "SecretCoStudioControl/1"

        def log_message(self, fmt, *args):  # keep the console clean; actions are logged by Controller
            log.debug("%s %s", self.address_string(), fmt % args)

        def _send(self, status, body, ctype="application/json", headers=None):
            data = body if isinstance(body, bytes) else json.dumps(body).encode()
            self.send_response(status)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            for k, v in (headers or {}).items():
                self.send_header(k, v)
            self.end_headers()
            self.wfile.write(data)

        def _authed(self):
            got = self.headers.get("Authorization", "")
            if got.startswith("Bearer ") and hmac.compare_digest(got[7:].strip().encode(), token_b):
                return True
            controller.on_event(f"refused a request with a wrong key from {self.client_address[0]}")
            self._send(401, {"ok": False, "error": "Wrong or missing key."})
            return False

        def _body(self):
            n = int(self.headers.get("Content-Length") or 0)
            if n > 64 * 1024:
                raise Refused("Request too big.", 413)
            raw = self.rfile.read(n) if n else b"{}"
            try:
                data = json.loads(raw or b"{}")
            except ValueError:
                raise Refused("Body must be JSON.", 400)
            if not isinstance(data, dict):
                raise Refused("Body must be a JSON object.", 400)
            return data

        def _run(self, fn):
            try:
                fn()
            except Refused as e:
                controller.on_event(f"refused: {e}")
                self._send(e.status, {"ok": False, "refused": str(e)})
            except (KeyError, TypeError, ValueError) as e:
                self._send(400, {"ok": False, "error": f"Bad request: {e}"})
            except Exception as e:  # noqa: BLE001
                log.exception("request failed")
                self._send(500, {"ok": False, "error": f"Something went wrong on Noah's PC: {e}"})

        def do_GET(self):
            if not self._authed():
                return
            url = urlparse(self.path)
            q = {k: v[0] for k, v in parse_qs(url.query).items()}

            def go():
                if url.path == "/status":
                    self._send(200, controller.status())
                elif url.path == "/windows":
                    self._send(200, {"windows": controller.windows()})
                elif url.path == "/screenshot":
                    png, scale, w = controller.screenshot(int(q["window"]), int(q.get("max_width", 1600)))
                    self._send(200, png, "image/png", {"X-Scale": f"{scale:.6f}", "X-Window-Title": json.dumps(w["title"])})
                elif url.path == "/list":
                    self._send(200, controller.upload_list())
                elif url.path == "/client":
                    with open(CLIENT_PATH, "rb") as f:
                        self._send(200, f.read(), "text/x-python; charset=utf-8")
                else:
                    self._send(404, {"ok": False, "error": "Unknown path."})

            self._run(go)

        def do_POST(self):
            if not self._authed():
                return
            path = urlparse(self.path).path

            def go():
                b = self._body()
                if path == "/focus":
                    self._send(200, controller.focus(int(b["window"])))
                elif path == "/click":
                    self._send(200, controller.click(int(b["window"]), b["x"], b["y"], b.get("button", "left"), b.get("double", False)))
                elif path == "/scroll":
                    self._send(200, controller.scroll(int(b["window"]), b["x"], b["y"], b.get("clicks", -3)))
                elif path == "/type":
                    self._send(200, controller.type_text(b.get("text")))
                elif path == "/key":
                    self._send(200, controller.key(b.get("key")))
                elif path == "/done":
                    self._send(200, controller.mark_done(b.get("title")))
                else:
                    self._send(404, {"ok": False, "error": "Unknown path."})

            self._run(go)

    return Handler


def serve(controller, token, host, port):
    httpd = ThreadingHTTPServer((host, port), make_handler(controller, token))
    httpd.daemon_threads = True
    return httpd
