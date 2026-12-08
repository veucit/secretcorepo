"""The control server: a tiny HTTP API that the AI (Claude Code via studioctl.exe, or Grok Bot) calls.

Every request needs the secret key ("Authorization: Bearer <key>"). Every action is checked by
Controller before anything happens on screen, and logged. Full Access can only be turned on
from Noah's PC (Controller.enable_full, called by the control window) - there is no HTTP route
for it, on purpose.

  GET  /status                      mode, time left, budget, paused/locked, windows, rules
  GET  /windows                     Studio's windows (id, title, rect, in front)
  GET  /screenshot?window=ID&max_width=1600   PNG of that Studio window (window contents only)
  GET  /text?window=ID              the window's controls/text via UI Automation
  POST /focus     {"window": ID}
  POST /click     {"window": ID, "x": .., "y": .., "button": "left"|"right", "double": false}
  POST /pick {"kind": "mesh"|"textures", "folder": "...", "files": [...], "all": false}   load files through Studio's picker
  POST /easy {"op": "batch_start"|"batch_status"|"continue", "args": {...}}   the plugin's hands-free run
  POST /thumb-info {"title": "..."}   what an item's thumbnail looks like inside
  POST /fit-view {"angle": "three_quarter"|"front"|"side"|"back"|"other_side"}
                  point Studio's 3D view at the dummy's head wearing the hair (only the camera moves)
  POST /learn {"action": "learn"|"show"|"reset", "hair_type": "Wolfcut", "ids": [123, ...]}
                  measure public Marketplace hairs (numbers only) so auto-fit starts from them
  POST /thumb     {"title": "...", "zoom": 0.8, "distance": 1.9, "orbit": 15, "pitch": -5, "reset": false, "view_only": false}
                  move an item's thumbnail camera (or only show it in the 3D view)
  POST /discard {"window": DIALOG}   close an upload form without uploading (Escape, then Discard)
  POST /await-upload {"window": DIALOG, "timeout": 60}   after fill-item: wait for Roblox's answer
  POST /click-text {"window": ID, "text": "Save to Roblox", "nth": null}   OCR the window, click that text
  POST /scroll    {"window": ID, "x": .., "y": .., "clicks": -3}
  POST /type      {"text": "...", "window": ID?}
  POST /key       {"key": "tab", "window": ID?}
  POST /select    {"window": ID, "label": "Creator", "option": "Secret Co", "at": [x, y]?}
  POST /batch     {"steps": [{"action": "click", ...}, ...], "shot": {"window": ID, "max_width": 1600}}
  GET  /items                        every item + status/problems (plugin's AI helper mode) or the list
  POST /fill-item {"title": "...", "submit": false}   fill one item's Save to Roblox form on the PC
  POST /wait      {"window": ID?, "texts": [..], "change": true, "timeout": 30, "shot": false}
  GET  /live?k=VIEW_KEY              Noah's live view page (view-only key; frames, status, STOP)
  GET  /client                       studioctl.py (the command-line tool for the AI's computer)
  GET  /list                         the upload list Noah loaded (titles, descriptions...)
  POST /done      {"title": "..."}       mark an item as handled

x/y are pixels in the latest screenshot of that window (the server undoes any shrinking).

The driver does the real screen work (driver_windows.py; a fake one in tests):
  studio_windows() -> [{"id", "title", "rect", "foreground"}]
  capture(window_id, rect, max_width) -> (png_bytes, scale)   scale = screenshot px / screen px
  root_at(x, y) -> {"id", "title", "rect", "studio": bool} | None
  element_chain(x, y) -> [(name, control_type), ...] | None
  studio_in_front() -> bool;  foreground_id() -> int | None;  focus(window_id) -> bool
  popup_texts() -> [str]       titles/texts of Studio's pop-up windows
  window_elements(window_id) -> [{"type", "name", "value", "rect", "automation_id"}]
  select_uia(window_id, label, option) -> {"chosen": str} | None (None = couldn't by UIA)
  ocr(rect) -> [(text, (l, t, r, b))] | None (None = OCR not available)
  click(x, y, button, double); scroll(x, y, clicks); paste(text); press(key)
"""

import base64
import collections
import hmac
import json
import logging
import os
import re
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

from . import bundle, fillitem


_com = threading.local()


def _com_init():
    """UI Automation is COM: every thread that uses it must join the multithreaded apartment."""
    if getattr(_com, "done", False):
        return
    _com.done = True
    try:
        import pythoncom  # Windows only (pywin32)

        pythoncom.CoInitializeEx(pythoncom.COINIT_MULTITHREADED)
    except Exception:  # noqa: BLE001 - not on Windows (tests), or already set up
        pass
from . import policy as P

log = logging.getLogger("studiocontrol")

FULL_ACCESS_PHRASE = "FULL ACCESS"
SAME_UPLOAD_SECONDS = 90  # spend clicks this close together are one upload (Submit, then Confirm)
MAX_BATCH_STEPS = 60


class Refused(Exception):
    def __init__(self, message, status=409):
        super().__init__(message)
        self.status = status


class Controller:
    def __init__(self, driver, settings=None, state_dir=None, on_event=None, clock=time.monotonic, sleep=time.sleep):
        s = settings or {}
        self.d = driver
        self.policy = P.Policy(s.get("blocked_click_words"), s.get("lock_words"), s.get("blocked_exact_names"),
                               s.get("full_access_hard_blocks"))
        self.min_gap = float(s.get("min_seconds_between_actions", 0.15))
        self.max_per_minute = int(s.get("max_actions_per_minute", 180))
        self.assumed_fee = int(s.get("assumed_upload_fee_robux", 750))
        self.fee_hint = None  # the fee fill-item read off the screen (Studio-drawn windows)
        self.pending_uploads = {}  # upload window id -> what fill-item saw there, for /await-upload
        self.state_dir = state_dir
        outer = on_event or (lambda text: None)
        self.recent_events = collections.deque(maxlen=40)

        def on_event_wrapped(text):
            self.recent_events.append(time.strftime("%H:%M:%S ") + text)
            outer(text)

        self.on_event = on_event_wrapped
        self.clock = clock
        self.sleep = sleep
        self.paused = False
        self.locked = None  # reason text while a payment window was seen
        self.shots = {}  # window id -> (scale, rect) of the latest screenshot
        self.active_window = None
        self.zones = self._load_json("zones.json", [])
        self.done = set(self._load_json("done.json", []))
        self._recent = []
        self._lock = threading.RLock()  # one action at a time
        self._state = threading.Lock()  # mode/pause flags - never held while acting, so STOP is instant
        # Full Access - always off at start
        self.mode = "normal"
        self.full_until = None  # clock() deadline, or None = until Noah turns it off
        self.budget = {"max_uploads": None, "max_robux": None}
        self.spent = {"uploads": 0, "robux": 0}
        self._upload = None  # {"at": clock, "fee": int, "fee_known": bool} for the upload in progress
        self.whole = False  # Full Access over the whole computer (not just Studio)
        self.bridge = None  # bridge.Bridge, set by the app (plugin's AI helper mode)
        self.shot_format = s.get("screenshot_format", "jpeg")
        self.shot_width = int(s.get("screenshot_max_width", 1000))
        self.fill_recipe = s.get("fill_recipe")  # None = fillitem.DEFAULT_RECIPE
        # folders the AI may load hair files from through Studio's file picker (Noah's choice)
        home = os.path.expanduser("~")
        self.pick_folders = [os.path.expandvars(os.path.expanduser(f)) for f in
                             (s.get("pick_folders") or [os.path.join(home, "Downloads")])]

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

    # Noah's controls (control window / hotkeys) - never reachable over HTTP ------------------
    def set_paused(self, paused):
        with self._state:
            self.paused = paused
            if not paused:
                self.locked = None
        self.on_event("PAUSED - the AI can't do anything" if paused else "Resumed - the AI can control Studio again")

    def enable_full(self, typed, minutes=60, max_uploads=None, max_robux=None, whole_computer=False):
        """Turn Full Access on. Only the control window on Noah's PC calls this."""
        if (typed or "").strip() != FULL_ACCESS_PHRASE:
            raise ValueError(f"Full Access not turned on - you need to type {FULL_ACCESS_PHRASE} exactly.")
        with self._state:
            self.mode = "full"
            self.full_until = None if minutes is None else self.clock() + float(minutes) * 60
            self.budget = {"max_uploads": int(max_uploads) if max_uploads else None,
                           "max_robux": int(max_robux) if max_robux else None}
            self.spent = {"uploads": 0, "robux": 0}
            self._upload = None
            self.locked = None
            self.paused = False
            self.whole = bool(whole_computer)
        limit = "until you turn it off" if minutes is None else f"for {int(minutes)} minutes"
        b = self.budget_text()
        scope = "see and click ANYTHING on this computer" if self.whole else "click Submit and pay upload fees in Studio"
        self.on_event(f"FULL ACCESS ON {limit}{' - budget ' + b if b else ''}. The AI can {scope}.")
        self._full_log({"event": "full_access_on", "minutes": minutes, "budget": self.budget, "whole_computer": self.whole})

    def end_full(self, reason="turned off"):
        with self._state:
            if self.mode != "full":
                return False
            self.mode = "normal"
            self.full_until = None
            self._upload = None
            self.whole = False
        self.on_event(f"Full Access OFF ({reason}). Back to Normal mode.")
        self._full_log({"event": "full_access_off", "reason": reason, "spent": dict(self.spent)})
        return True

    def stop(self):
        """The big STOP button: end Full Access and pause everything."""
        self.end_full("STOP pressed")
        self.set_paused(True)

    def tick(self):
        """Ends Full Access when its time is up or its budget is spent. Called often."""
        if self.mode != "full":
            return
        now = self.clock()
        if self.full_until is not None and now >= self.full_until:
            self.end_full("time limit reached")
        elif self._budget_exhausted() and (self._upload is None or now - self._upload["at"] > SAME_UPLOAD_SECONDS):
            self.end_full("budget used up")

    def time_left(self):
        if self.mode != "full":
            return 0
        if self.full_until is None:
            return None
        return max(0, int(self.full_until - self.clock()))

    def budget_text(self):
        parts = []
        if self.budget["max_uploads"]:
            parts.append(f"{self.spent['uploads']}/{self.budget['max_uploads']} uploads")
        if self.budget["max_robux"]:
            parts.append(f"{self.spent['robux']}/{self.budget['max_robux']} Robux")
        return ", ".join(parts)

    def _budget_exhausted(self):
        b, s = self.budget, self.spent
        return bool((b["max_uploads"] and s["uploads"] >= b["max_uploads"])
                    or (b["max_robux"] and s["robux"] >= b["max_robux"]))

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

    # Full Access log ------------------------------------------------------------------------
    def _full_log(self, entry, window=None):
        p = self._path("full_access_log.jsonl")
        if not p:
            return
        entry = dict(entry)
        entry["time"] = time.strftime("%Y-%m-%d %H:%M:%S")
        if window is not None:
            entry["window"] = window.get("title")
            try:
                png, _ = self.d.capture(window["id"], window["rect"], 320)
                shots = self._path("full_access_shots")
                os.makedirs(shots, exist_ok=True)
                name = time.strftime("%Y%m%d-%H%M%S") + f"-{int(self.clock() * 1000) % 1000:03d}.png"
                with open(os.path.join(shots, name), "wb") as f:
                    f.write(png)
                entry["thumbnail"] = "full_access_shots/" + name
            except Exception:  # noqa: BLE001
                entry["thumbnail"] = None
        with open(p, "a", encoding="utf-8") as f:
            f.write(json.dumps(entry, ensure_ascii=False) + "\n")

    # checks -----------------------------------------------------------------------------------
    def _guard(self, wait=False):
        self.tick()
        if self.paused:
            raise Refused("Noah has paused remote control. Wait for him to resume it.", 423)
        hit = self.policy.lock_text(self.d.popup_texts(), self.mode)
        if hit:
            self.locked = hit
            if self.mode == "full":
                self.end_full("a real-money window appeared")
            self.on_event(f"LOCKED: a payment-looking window is open (\"{hit[:80]}\"). Press resume when it's dealt with.")
        if self.locked:
            raise Refused(f"A purchase/payment window is showing (\"{self.locked[:80]}\"). I'm locked until Noah deals with it and resumes me. Ask Noah.", 423)
        now = self.clock()
        self._recent = [t for t in self._recent if now - t < 60]
        if len(self._recent) >= self.max_per_minute:
            raise Refused("Too many actions this minute - slow down.", 429)
        if self._recent and now - self._recent[-1] < self.min_gap:
            if not wait:
                raise Refused("Too fast - wait a moment between actions.", 429)
            self.sleep(self.min_gap - (now - self._recent[-1]))
            now = self.clock()
        self._recent.append(now)

    def _bot_windows(self):
        """The windows the AI may use: Studio's, or every window (+ id 0 = whole screen) in
        whole-computer Full Access."""
        if self.mode == "full" and self.whole:
            # never Studio Control's own window: the AI must not be able to switch Full Access on/off
            wins = [dict(w) for w in self.d.all_windows() if not w.get("own")]
            wins.append({"id": 0, "title": "Whole screen", "rect": list(self.d.screen_rect()), "foreground": False})
            return wins
        return self.d.studio_windows()

    def _window(self, wid):
        for w in self._bot_windows():
            if w["id"] == wid:
                return w
        if self.mode != "full" or not self.whole:
            raise Refused("That isn't an open Roblox Studio window. Call /windows (or take a new screenshot).", 404)
        raise Refused("That window isn't open any more. Call /windows (or take a new screenshot).", 404)

    def _bring_front(self, w):
        if w["id"] == 0:
            return
        if self.d.foreground_id() != w["id"]:
            if not self.d.focus(w["id"]):
                raise Refused("I couldn't bring that Studio window to the front. Ask Noah to click on it.")
        self.active_window = w["id"]

    def _screen_point(self, w, x, y):
        shot = self.shots.get(w["id"])
        if not shot:
            raise Refused("Take a screenshot of this window first, so we agree on coordinates.")
        scale, rect = shot
        if (rect[2] - rect[0], rect[3] - rect[1]) != (w["rect"][2] - w["rect"][0], w["rect"][3] - w["rect"][1]):
            raise Refused("The window changed size since your screenshot. Take a new screenshot.")
        try:
            sx = w["rect"][0] + round(float(x) / scale)
            sy = w["rect"][1] + round(float(y) / scale)
        except (TypeError, ValueError, OverflowError):
            raise Refused("x and y must be numbers from your screenshot.", 400) from None
        if not P.inside((sx, sy), w["rect"]):
            raise Refused("That spot is outside the window.")
        return sx, sy

    def _own_in_front(self):
        fg = self.d.foreground_id()
        if fg is None or not hasattr(self.d, "all_windows"):
            return False
        return any(w.get("own") and w["id"] == fg for w in self.d.all_windows())

    def _check_point(self, sx, sy):
        root = self.d.root_at(sx, sy)
        if root and root.get("own"):
            raise Refused("That spot is Studio Control's own window. The AI never clicks it - only Noah does.")
        if self.mode == "full" and self.whole:
            root = root or {"id": None, "title": "", "rect": [0, 0, 0, 0], "studio": False}
        elif not root or not root["studio"]:
            raise Refused("Something other than Roblox Studio is on top at that spot. I only click Studio.")
        if self.mode != "full":
            z = P.in_zone((sx, sy), root["title"], root["rect"], self.zones)
            if z:
                raise Refused("That spot is in a no-click zone Noah marked (e.g. Submit). Noah clicks that himself.")
        chain = self.d.element_chain(sx, sy) or []
        studio = bool(root.get("studio"))
        # A pop-up Studio draws itself (e.g. Asset Configuration) may only give Windows its frame's
        # name, so read its words too. The main window's panels are left alone.
        drawn = studio and "roblox studio" not in (root.get("title") or "").lower()
        if not any((n or "").strip() for n, _ in chain[:5]):
            # Windows can't tell what's under the mouse (e.g. a panel Studio draws itself). Read the
            # words around the spot instead, so a nameless Submit/Buy button is still never clicked.
            seen = self.d.ocr([sx - 160, sy - 22, sx + 160, sy + 22]) if hasattr(self.d, "ocr") else None
            if seen is None:
                if self.mode != "full":
                    raise Refused("I can't tell what's at that spot (Windows doesn't name it and screen reading isn't available), "
                                  "so in Normal mode I won't click it. Use `text`/`shot` to find a named control, or ask Noah.")
            else:
                chain = self._words_at(seen, sx, sy, drawn) + chain
        elif drawn and not any((n or "").strip() and ct not in ("Window", "Pane") for n, ct in chain[:5]) \
                and hasattr(self.d, "ocr_spot"):
            seen = self.d.ocr_spot([sx - 160, sy - 22, sx + 160, sy + 22])
            if seen:
                chain = self._words_at(seen, sx, sy, drawn) + chain
        bad = self.policy.blocked_click(chain, self.mode, studio=studio)
        if not bad and chain and chain[0][1] == "Button" and len(chain) > 1:
            # OCR words come first as pseudo-buttons: check each of them too
            for t, ct in chain:
                if ct != "Button":
                    break
                bad = self.policy.blocked_click([(t, ct)], self.mode, studio=studio)
                if bad:
                    break
        if bad:
            if self.mode == "full":
                raise Refused(f"That's \"{bad[:60]}\" - even in Full Access I never touch prices, sales, buying Robux/Premium or deleting (Noah's hard blocks).")
            raise Refused(f"That's \"{bad[:60]}\" - I never click submit/upload/buy/pay/confirm/publish/OK/save/delete buttons. Tell Noah it's ready for him to check and click.")
        return chain, root

    def _words_at(self, seen, sx, sy, drawn):
        """Words read around a click spot, as pseudo-buttons for the safety rules. In a Studio-drawn
        pop-up, a bare number under the mouse is the upload fee button ("80" by a Robux icon): Submit."""
        row = [(t, r) for t, r in seen if t and abs(((r[1] + r[3]) // 2) - sy) <= 22]

        def gap(r):  # how far the spot is from the word, sideways (0 = on it)
            return max(r[0] - sx, 0, sx - r[2])
        row.sort(key=lambda tr: gap(tr[1]))  # the word under the mouse first: it's what gets clicked
        near = [(t, "Button") for t, _ in row]
        # the fee button: on its number or icon (within 30 px), or nearer to it than to any other word
        fee = [P.fee_number(t) for i, (t, r) in enumerate(row)
               if P.fee_number(t) is not None and (gap(r) <= 30 or i == 0)]
        if fee and drawn:
            near = [("Submit", "Button")] + near
            if self.mode == "full" and self.fee_hint is None:
                self.fee_hint = fee[0]  # for _spend_check; _click_screen puts the old value back
        return near

    def _spend_check(self, chain):
        """Full Access: count Robux-spending clicks against the budget, before they happen."""
        if self.mode != "full":
            return None
        name = self.policy.spend_click(chain)
        if not name:
            return None
        now = self.clock()
        fee = P.robux_amount(self.d.popup_texts())
        if fee is None and self.fee_hint is not None:  # read off the screen by fill-item
            fee = self.fee_hint
        # A Submit followed by its fee confirmation is ONE upload: at most ONE follow-up click within
        # SAME_UPLOAD_SECONDS of the first one (the window doesn't slide, so it can't be stretched).
        # Anything more counts as another upload: counting too much is safe, too little is not.
        new_upload = (self._upload is None or now - self._upload["at"] > SAME_UPLOAD_SECONDS
                      or self._upload.get("merged", 0) >= 1)
        b, s = self.budget, self.spent
        if new_upload:
            if b["max_uploads"] and s["uploads"] >= b["max_uploads"]:
                self.end_full("upload budget reached")
                raise Refused(f"The Full Access budget is used up ({s['uploads']} uploads). I'm back in Normal mode - tell Noah.")
            cost = fee if fee is not None else self.assumed_fee
            if b["max_robux"] and s["robux"] + cost > b["max_robux"]:
                self.end_full("Robux budget reached")
                raise Refused(f"This would go over the Robux budget ({s['robux']} + {cost} > {b['max_robux']}). I'm back in Normal mode - tell Noah.")
            s["uploads"] += 1
            s["robux"] += cost
            self._upload = {"at": now, "fee": cost, "fee_known": fee is not None, "merged": 0}
        else:
            if fee is not None and not self._upload["fee_known"]:
                # replace the assumed fee with the real one now that it's visible
                new_total = s["robux"] - self._upload["fee"] + fee
                if b["max_robux"] and new_total > b["max_robux"]:
                    self.end_full("Robux budget reached")
                    raise Refused(f"The fee ({fee} Robux) would go over the Robux budget. I'm back in Normal mode - tell Noah.")
                s["robux"] = new_total
                self._upload.update({"fee": fee, "fee_known": True})
            self._upload["merged"] = self._upload.get("merged", 0) + 1
        self.on_event(f"SPEND click \"{name}\" - {self.budget_text() or str(s['uploads']) + ' uploads'}")
        return name

    # actions ------------------------------------------------------------------------------------
    def status(self):
        self.tick()
        left = self.time_left()
        return {
            "version": bundle.VERSION,
            "mode": self.mode,
            "whole_computer": self.mode == "full" and self.whole,
            "plugin_connected": bool(self.bridge and self.bridge.connected()),
            "plugin": self.bridge.plugin_info() if self.bridge else None,
            "hands_free_run": self.bridge.easy if self.bridge else None,
            "full_access_time_left_s": left,
            "full_access_budget": self.budget if self.mode == "full" else None,
            "full_access_spent": self.spent if self.mode == "full" else None,
            "hard_blocks": self.policy.hard_block_names(),
            "paused": self.paused,
            "locked": self.locked,
            "studio_in_front": self.d.studio_in_front(),
            "windows": self._bot_windows(),
            "allowed_keys": "all except Windows/leave-Studio keys" + (" and Delete" if self.policy.hard.get("delete") else "")
            if self.mode == "full" else sorted(P.ALLOWED_KEYS),
            "never_clicks": (self.policy.click_words + sorted(self.policy.exact)) if self.mode == "normal" else self.policy.hard_block_names(),
            "no_click_zones": len(self.zones),
            "rules": (
                "FULL ACCESS: you may click Submit and pay upload fees within the budget. Still never touch prices, sales, buying Robux/Premium, or delete anything (unless Noah unticked those). Stop and tell Noah about errors or anything unexpected."
                if self.mode == "full" else
                "NORMAL: Only Roblox Studio. Never Submit/Upload/Buy/Pay/Confirm/Publish/OK/Save/Delete, never Enter/Space/Delete keys, never prices or sales, never delete anything. Fill the form, then stop and tell Noah it's ready for him to check and submit. Stop and ask Noah at any payment, error or anything unexpected."
            ),
        }

    def windows(self):
        self.tick()
        return self._bot_windows()

    def screenshot(self, wid, max_width=None, fmt=None):
        with self._lock:
            self.tick()
            if self.paused:
                raise Refused("Noah has paused remote control.", 423)
            w = self._window(wid)
            fmt = fmt if fmt in ("png", "jpeg") else self.shot_format
            png, scale = self.d.capture(w["id"], w["rect"], max(320, min(int(max_width or self.shot_width), 4000)), fmt)
            self.shots[wid] = (scale, tuple(w["rect"]))
            self.active_window = wid
            return png, scale, w

    def window_text(self, wid):
        with self._lock:
            self.tick()
            if self.paused:
                raise Refused("Noah has paused remote control.", 423)
            w = self._window(wid)
            scale = self.shots[wid][0] if wid in self.shots else 1.0
            out = []
            for e in self.d.window_elements(wid) or []:
                l, t, r, b = e.get("rect") or (0, 0, 0, 0)
                item = {"type": e.get("type"), "name": e.get("name") or ""}
                if e.get("value"):
                    item["value"] = e["value"]
                if e.get("automation_id"):
                    item["id"] = e["automation_id"]
                if r > l and b > t:
                    item["x"] = round(((l + r) / 2 - w["rect"][0]) * scale)
                    item["y"] = round(((t + b) / 2 - w["rect"][1]) * scale)
                out.append(item)
            return {"window": wid, "title": w["title"], "scale": scale,
                    "note": "x/y = centre of each control in screenshot pixels" + ("" if wid in self.shots else " (no screenshot yet: scale 1)"),
                    "elements": out}

    def focus(self, wid):
        with self._lock:
            self._guard()
            w = self._window(wid)
            self._bring_front(w)
            self.on_event(f"focus window {wid}")
            return {"ok": True}

    def _click_screen(self, sx, sy, button, double, w, spend_as=None):
        """Every click (the AI's or fill-item's) goes through here: safety checks, budget, log.
        spend_as: fill-item says "this is the Submit button" so it always counts, even if unnamed."""
        if self.paused:
            raise Refused("Noah has paused remote control.", 423)
        hint = self.fee_hint
        try:
            chain, root = self._check_point(sx, sy)
            name = chain[0][0] if chain else None
            spend = self._spend_check(([(spend_as, "Button")] if spend_as else []) + chain)
        finally:
            self.fee_hint = hint
        if self.mode == "full":
            self._full_log({"action": "click", "button": button, "double": bool(double), "screen": [sx, sy], "clicked": name, "spend": spend}, w)
        self.d.click(sx, sy, button, bool(double))
        return name, spend

    def click(self, wid, x, y, button="left", double=False, wait=False):
        if button not in ("left", "right"):
            raise Refused("button must be left or right.", 400)
        with self._lock:
            self._guard(wait)
            w = self._window(wid)
            sx, sy = self._screen_point(w, x, y)
            self._bring_front(w)
            name, spend = self._click_screen(sx, sy, button, double, w)
            self.on_event(f"{'double-' if double else ''}{button} click at ({x},{y}) in window {wid}" + (f" on \"{name}\"" if name else ""))
            return {"ok": True, "clicked": name, "spend": spend}

    def click_text(self, wid, text, button="left", double=False, nth=None, wait=False):
        """Read the window off the screen, find `text` and click its middle - one call instead of
        shot + click. Exact matches win over "starts with" over "contains"; if several lines match
        equally, it says where they are instead of guessing (pass nth to pick one, 1 = top)."""
        if button not in ("left", "right"):
            raise Refused("button must be left or right.", 400)
        want = " ".join(str(text or "").lower().split())
        if not want:
            raise Refused("Say which text to click.", 400)
        if not hasattr(self.d, "ocr"):
            raise Refused("Windows OCR isn't available here, so I can't read the screen.")
        with self._lock:
            self._guard(wait)
            w = self._target_window(wid)
            self._bring_front(w)
            self.sleep(0.2)
            w = self._window(w["id"])
            if self.d.foreground_id() != w["id"] and w["id"] != 0:
                raise Refused("That Studio window isn't in front, so I can't read it.")
            read = self.d.ocr(w["rect"])
            if read is None:
                raise Refused("Windows OCR isn't available on this PC, so I can't read the screen.")
            norm = [(" ".join(t.lower().split()), t, r) for t, r in read]
            hits = []
            for test in (lambda n: n == want, lambda n: n.startswith(want), lambda n: want in n):
                hits = [(t, r) for n, t, r in norm if test(n)]
                if hits:
                    break
            if not hits:
                seen = ", ".join(f'"{t}"' for _, t, _ in norm[:40])
                raise Refused(f"I couldn't read \"{text}\" in that window. On screen: {seen or 'nothing readable'}")
            hits.sort(key=lambda h: (h[1][1], h[1][0]))
            if len(hits) > 1:
                if not nth:
                    where = "; ".join(f'{i + 1}: "{t}" at ({(r[0] + r[2]) // 2 - w["rect"][0]},{(r[1] + r[3]) // 2 - w["rect"][1]})'
                                      for i, (t, r) in enumerate(hits[:10]))
                    raise Refused(f"\"{text}\" is on screen {len(hits)} times ({where}). Add --nth N to pick one (1 = top).")
                if not 1 <= int(nth) <= len(hits):
                    raise Refused(f"There are only {len(hits)} matches.", 400)
                hits = [hits[int(nth) - 1]]
            t, r = hits[0]
            sx, sy = (r[0] + r[2]) // 2, (r[1] + r[3]) // 2
            # the words I read are what the AI asked for: hold them to the same rules as a named button.
            # A bare number in a Studio-drawn window is the upload fee button, i.e. Submit.
            fee = P.fee_number(t) if "roblox studio" not in (w.get("title") or "").lower() else None
            as_name = "Submit" if fee is not None else t
            bad = self.policy.blocked_click([(as_name, "Button")], self.mode, studio=True)
            if bad:
                if self.mode == "full":
                    raise Refused(f"That's \"{bad[:60]}\" - even in Full Access I never touch prices, sales, buying Robux/Premium or deleting (Noah's hard blocks).")
                raise Refused(f"That's \"{bad[:60]}\" - I never click submit/upload/buy/pay/confirm/publish/OK/save/delete buttons. Tell Noah it's ready for him to check and click.")
            pays = as_name if self.mode == "full" and self.policy.spend_click([(as_name, "Button")]) else None
            old_hint = self.fee_hint
            if fee is not None:
                self.fee_hint = fee
            try:
                name, spend = self._click_screen(sx, sy, button, bool(double), w, spend_as=pays)
            finally:
                self.fee_hint = old_hint
            self.on_event(f"{'double-' if double else ''}{button} click on \"{t}\" (read from the screen) in window {w['id']}")
            return {"ok": True, "clicked": name or t, "read": t, "spend": spend,
                    "at": [sx - w["rect"][0], sy - w["rect"][1]], "window": w["id"]}

    def scroll(self, wid, x, y, clicks, wait=False):
        clicks = max(-20, min(20, int(clicks)))
        with self._lock:
            self._guard(wait)
            w = self._window(wid)
            sx, sy = self._screen_point(w, x, y)
            self._bring_front(w)
            root = self.d.root_at(sx, sy)
            if not (self.mode == "full" and self.whole) and (not root or not root["studio"]):
                raise Refused("Something other than Roblox Studio is on top at that spot.")
            chain = self.d.element_chain(sx, sy) or []
            if any(ct in ("ComboBox", "Spinner", "Slider", "Edit") for _, ct in chain[:3]):
                # the mouse wheel changes these (a dropdown, a number box) without opening them
                raise Refused("That spot is a dropdown / number box: scrolling would change its value. Scroll a list or the window instead.")
            self.d.scroll(sx, sy, clicks)
            self.on_event(f"scroll {clicks} at ({x},{y}) in window {wid}")
            return {"ok": True}

    def _target_window(self, wid):
        if wid is None and self.active_window is not None:
            # the window of the last shot (often a menu) may have closed since: then use the Studio
            # window in front, else the biggest one (the main window)
            wins = self._bot_windows()
            if any(w["id"] == self.active_window for w in wins):
                return self._window(self.active_window)
            self.active_window = None
            front = [w for w in wins if w.get("foreground")]
            if front:
                return front[0]
            real = [w for w in wins if w["id"] != 0]
            if real:
                return max(real, key=lambda w: (w["rect"][2] - w["rect"][0]) * (w["rect"][3] - w["rect"][1]))
        wid = wid if wid is not None else self.active_window
        if wid is None:
            front = [w for w in self._bot_windows() if w.get("foreground")]
            if not front:
                raise Refused("Say which window (take a screenshot of it first).")
            return front[0]
        return self._window(int(wid))

    def type_text(self, text, wid=None, wait=False):
        if not isinstance(text, str) or not text:
            raise Refused("Nothing to type.", 400)
        if len(text) > P.MAX_TEXT:
            raise Refused(f"Text too long (max {P.MAX_TEXT} characters).", 400)
        with self._lock:
            self._guard(wait)
            w = self._target_window(wid)
            self._bring_front(w)
            if not (self.mode == "full" and self.whole) and not self.d.studio_in_front():
                raise Refused("Roblox Studio isn't the window in front, so I won't type.")
            if self._own_in_front():
                raise Refused("Studio Control's own window is in front. The AI never types into it.")
            if self.mode == "full":
                self._full_log({"action": "type", "text": text[:200]}, w)
            self.d.paste(text)
            preview = text.replace("\n", " ")[:50]
            self.on_event(f"typed \"{preview}\"" + ("…" if len(text) > 50 else ""))
            return {"ok": True}

    def key(self, key, wid=None, wait=False):
        self.tick()  # a Full Access that just ended must not decide this key
        k = P.normalize_key(key)
        if not self.policy.key_allowed(k, self.mode, self.mode == "full" and self.whole):
            if self.mode == "full":
                raise Refused(f"Key \"{key}\" isn't allowed (Windows keys, leaving Studio" + (", Delete" if self.policy.hard.get("delete") else "") + ").", 400)
            raise Refused(f"Key \"{key}\" isn't allowed. Allowed: {', '.join(sorted(P.ALLOWED_KEYS))}. (Never Enter or Space.)", 400)
        with self._lock:
            self._guard(wait)
            # check again: Full Access may have ended while this waited for the lock
            if not self.policy.key_allowed(k, self.mode, self.mode == "full" and self.whole):
                raise Refused(f"Key \"{key}\" isn't allowed any more (Full Access ended).", 400)
            w = self._target_window(wid)
            self._bring_front(w)
            if not (self.mode == "full" and self.whole) and not self.d.studio_in_front():
                raise Refused("Roblox Studio isn't the window in front, so I won't press keys.")
            if self._own_in_front():
                raise Refused("Studio Control's own window is in front. The AI never presses keys into it.")
            spend = None
            if self.mode == "full" and k.split("+")[-1] in ("enter", "space"):
                # Enter/Space press the focused/default button - count it like a click on it.
                spend = self._spend_check([("submit", "Button")]) if self._focus_may_spend(w) else None
                self._full_log({"action": "key", "key": k, "spend": spend}, w)
            elif self.mode == "full":
                self._full_log({"action": "key", "key": k}, w)
            self.d.press(k)
            self.on_event(f"key {k}")
            return {"ok": True, "spend": spend}

    def _focus_may_spend(self, w):
        # We can't see which button Enter will press, so in a window offering Submit/Pay/etc.
        # Enter counts as a possible spend (conservative: it uses up budget, never overspends).
        names = [e.get("name") or "" for e in (self.d.window_elements(w["id"]) or []) if e.get("type") == "Button"]
        return any(self.policy.spend_click([(n, "Button")]) for n in names)

    def select(self, wid, label, option, at=None, wait=False):
        if not option:
            raise Refused("Say which option to pick.", 400)
        if label is not None and 0 < len(label.strip()) < 3:
            raise Refused("Give the dropdown's whole label (at least 3 letters).", 400)
        self.tick()
        with self._lock:
            self._guard(wait)
            w = self._window(wid)
            self._bring_front(w)
            bad = self.policy.blocked_click([(option, "ListItem")], self.mode) or self.policy.blocked_click([(label or "", "ComboBox")], self.mode)
            if bad:
                raise Refused(f"\"{bad}\" isn't something I'm allowed to choose.")
            r = self.d.select_uia(wid, label, option)
            if r:
                self.on_event(f"selected \"{r['chosen']}\" in \"{label}\" (UI Automation)")
                return {"ok": True, "chosen": r["chosen"], "method": "uia"}
            if not at:
                raise Refused(f"I couldn't find the \"{label}\" list through Windows. Send its position too (\"at\": [x, y] from your screenshot) and I'll open it and find \"{option}\" by reading the screen.")
            return self._select_ocr(w, option, at)

    def _select_ocr(self, w, option, at):
        before = {x["id"] for x in self.d.studio_windows()}
        sx, sy = self._screen_point(w, at[0], at[1])
        self._click_screen(sx, sy, "left", False, w)
        self.sleep(0.4)
        popups = [x for x in self.d.studio_windows() if x["id"] not in before]
        area = popups[0]["rect"] if popups else w["rect"]
        scroll_at = (((area[0] + area[2]) // 2, (area[1] + area[3]) // 2) if popups else (sx, sy + 120))
        want = option.strip().lower()
        for _ in range(15):
            found = self.d.ocr(area)
            if found is None:
                self._click_screen(sx, sy, "left", False, w)  # close it (never Escape: forms ask to discard)
                raise Refused("Windows OCR isn't available on this PC, so I can't read the list. Use click + scroll instead.")
            hit = next(((t, r) for t, r in found if t.strip().lower() == want), None) or \
                next(((t, r) for t, r in found if t.strip().lower().startswith(want)), None)
            if hit:
                text, (l, t, r, b) = hit
                cx, cy = (l + r) // 2, (t + b) // 2
                self._click_screen(cx, cy, "left", False, w)
                self.on_event(f"selected \"{text}\" (read from the screen)")
                return {"ok": True, "chosen": text, "method": "ocr"}
            self.d.scroll(scroll_at[0], scroll_at[1], -3)
            self.sleep(0.25)
        self._click_screen(sx, sy, "left", False, w)  # close it by clicking its box again, never Escape
        raise Refused(f"I couldn't find \"{option}\" in that list (scrolled 15 times). I clicked the list's box to close "
                      "it: check it's closed (and no \"discard\" question is open) with `text`.")

    BATCH_ACTIONS = ("click", "type", "key", "scroll", "select", "wait", "focus")

    def batch(self, steps, shot=None):
        if not isinstance(steps, list) or not steps:
            raise Refused("steps must be a non-empty list.", 400)
        if len(steps) > MAX_BATCH_STEPS:
            raise Refused(f"At most {MAX_BATCH_STEPS} steps per batch.", 400)
        results = []
        stopped = None
        with self._lock:
            for i, st in enumerate(steps):
                a = (st or {}).get("action")
                try:
                    if a == "click":
                        r = self.click(int(st.get("window", self.active_window or 0)), st["x"], st["y"], st.get("button", "left"), st.get("double", False), wait=True)
                    elif a == "type":
                        r = self.type_text(st.get("text"), st.get("window"), wait=True)
                    elif a == "key":
                        r = self.key(st.get("key"), st.get("window"), wait=True)
                    elif a == "scroll":
                        r = self.scroll(int(st.get("window", self.active_window or 0)), st["x"], st["y"], st.get("clicks", -3), wait=True)
                    elif a == "select":
                        r = self.select(int(st.get("window", self.active_window or 0)), st.get("label"), st.get("option"), st.get("at"), wait=True)
                    elif a == "focus":
                        r = self.focus(int(st["window"]))
                    elif a == "wait":
                        secs = max(0.0, min(5.0, float(st.get("seconds", 0.5))))
                        self.sleep(secs)
                        r = {"ok": True, "waited": secs}
                    else:
                        raise Refused(f"Unknown action \"{a}\". Use one of: {', '.join(self.BATCH_ACTIONS)}.", 400)
                    results.append({"step": i + 1, "action": a, **r})
                except Refused as e:
                    results.append({"step": i + 1, "action": a, "ok": False, "refused": str(e)})
                    stopped = i + 1
                    break
                except (KeyError, TypeError, ValueError) as e:
                    results.append({"step": i + 1, "action": a, "ok": False, "error": f"bad step: {e}"})
                    stopped = i + 1
                    break
            out = {"ok": stopped is None, "stopped_at_step": stopped, "results": results}
            shot = shot or {}
            sw = shot.get("window", self.active_window)
            if sw is not None and not self.paused:
                try:
                    fmt = shot.get("format") if shot.get("format") in ("png", "jpeg") else self.shot_format
                    img, scale, w = self.screenshot(int(sw), shot.get("max_width"), fmt)
                    out["screenshot"] = {"window": w["id"], "title": w["title"], "scale": scale, "format": fmt,
                                         "png_base64" if fmt == "png" else "jpeg_base64": base64.b64encode(img).decode()}
                except Refused as e:
                    out["screenshot_error"] = str(e)
            return out

    # AI helpers: items, fill-item, wait ---------------------------------------------------
    def items(self):
        """Every item as cheap text: from the plugin's AI helper mode if it's on, else the list."""
        if self.bridge and self.bridge.connected():
            done = self.done
            items = [dict(i, done=True) if (i.get("title") or "").strip().lower() in done else i for i in self.bridge.items]
            return {"source": "plugin", "selected": self.bridge.selected, "items": items}
        data = self.upload_list()
        return {"source": "upload list (turn on the plugin's AI helper mode for live status)", "items": data["items"]}

    def fill_item(self, title, submit=False, stop_at_confirm=False):
        if not title:
            raise Refused("Say which item (its title).", 400)
        with self._lock:
            self.tick()
            if self.paused:
                raise Refused("Noah has paused remote control.", 423)
            return fillitem.run(self, title, bool(submit), stop_at_confirm=bool(stop_at_confirm))

    PICK_EXT = {"mesh": (".obj", ".fbx"), "textures": (".png", ".jpg", ".jpeg")}

    def _pick_paths(self, kind, folder, files, all_files):
        """Check what the AI asked to load: only in Noah's allowed folders, only hair files."""
        if kind not in self.PICK_EXT:
            raise Refused("Say --mesh or --textures.", 400)
        if not isinstance(folder, str) or not folder.strip():
            raise Refused("Say which folder.", 400)
        real = os.path.realpath(os.path.expandvars(os.path.expanduser(folder.strip())))
        roots = [os.path.realpath(r) for r in self.pick_folders]
        if not any(os.path.normcase(real) == os.path.normcase(r) or
                   os.path.normcase(real).startswith(os.path.normcase(r) + os.sep) for r in roots):
            raise Refused(f"I only open files from {', '.join(self.pick_folders)} (Noah's choice in control_settings.json, "
                          "\"pick_folders\"). Ask Noah to put the files there.")
        if not os.path.isdir(real):
            raise Refused(f"There's no folder {folder}.", 404)
        ext = self.PICK_EXT[kind]
        if all_files:
            files = sorted(n for n in os.listdir(real) if n.lower().endswith(ext) and os.path.isfile(os.path.join(real, n)))
        files = [f for f in (files or []) if isinstance(f, str) and f.strip()]
        if not files:
            raise Refused(f"No {'/'.join(ext)} files to load in {folder}.", 404)
        out = []
        for f in files:
            f = f.strip()
            if os.path.basename(f) != f or f in (".", "..") or '"' in f:
                raise Refused(f"\"{f}\" must be a plain file name inside the folder.", 400)
            if not f.lower().endswith(ext):
                raise Refused(f"\"{f}\" isn't a {'/'.join(ext)} file.", 400)
            full = os.path.join(real, f)
            if not os.path.isfile(full):
                raise Refused(f"There's no file {f} in {folder}.", 404)
            out.append((f, full, os.path.getsize(full)))
        if kind == "mesh" and len(out) != 1:
            raise Refused("Give exactly one mesh file.", 400)
        return real, out

    def pick_files(self, kind, folder, files=None, all_files=False):
        """Load hair files into the plugin through Studio's own file picker: the plugin opens it,
        then I type the folder and the file names into its "File name" box and press Open."""
        real, picked = self._pick_paths(kind, folder, files, all_files)
        if not (self.bridge and self.bridge.connected()):
            raise Refused("The plugin's AI helper mode isn't on.")
        if not hasattr(self.d, "file_dialog_submit"):
            raise Refused("This PC can't fill Windows' file picker.")
        with self._lock:
            self._guard()
            before = {w["id"] for w in self.d.studio_windows()}
            res = self.bridge.command("pick_" + ("mesh" if kind == "mesh" else "textures"), "", timeout=10)
            if not res.get("ok"):
                raise Refused("The plugin couldn't open the picker: " + str(res.get("message")))
            seq = res.get("picker_seq")
            want_kind = "mesh" if kind == "mesh" else "textures"
            dlg, waited = None, 0.0
            while dlg is None and waited < 15:
                self.sleep(0.3)
                waited += 0.3
                dlg = next((w for w in self.d.studio_windows() if w["id"] not in before and self.d.is_file_dialog(w["id"])), None)
            if dlg is None:
                raise Refused("Studio's file picker didn't open (or Windows can't see it). Ask Noah to look at Studio.")
            self.on_event(f"pick: filling Studio's file picker ({len(picked)} file(s) from {real})")
            if kind == "mesh" or len(picked) == 1:
                ok = self.d.file_dialog_submit(dlg["id"], picked[0][1])
            else:
                # Full paths, each in quotes: Windows takes them whatever folder the picker is showing.
                names = " ".join(f'"{p}"' for _, p, _ in picked)
                ok = self.d.file_dialog_submit(dlg["id"], names)
            def gone(limit):
                waited = 0.0
                while waited < limit:
                    self.sleep(0.3)
                    waited += 0.3
                    if not any(w["id"] == dlg["id"] for w in self.d.studio_windows()):
                        return True
                return False

            closed = ok and gone(10 if kind == "mesh" or len(picked) == 1 else 4)
            if ok and not closed and kind != "mesh" and len(picked) > 1:
                # Older pickers don't take several full paths: go to the folder, then the names.
                ok = self.d.file_dialog_submit(dlg["id"], real)
                self.sleep(1.0)
                names = " ".join(f'"{n}"' for n, _, _ in picked)
                ok = ok and self.d.file_dialog_submit(dlg["id"], names)
                closed = ok and gone(10)
            if not ok or not closed:
                self.d.file_dialog_cancel(dlg["id"])
                raise Refused("Studio's file picker didn't take the files (it's cancelled now). Check the names and try again.")
            picker, waited = None, 0.0
            while waited < 30:
                picker = (self.bridge.easy or {}).get("picker") or {}
                mine = picker.get("kind") == want_kind and (seq is None or picker.get("seq") == seq)
                if mine and picker.get("state") in ("done", "cancelled", "error"):
                    break
                if not mine:
                    picker = {}
                self.sleep(0.5)
                waited += 0.5
            loaded = picker.get("files") or [] if picker else []
            out = {"ok": picker.get("state") == "done", "state": picker.get("state"), "folder": real,
                   "files": [{"name": n, "bytes": size} for n, _, size in picked],
                   "loaded": loaded, "error": picker.get("error")}
            if picker.get("state") == "done" and len(loaded) != len(picked):
                out["warning"] = f"Asked for {len(picked)} file(s), the plugin has {len(loaded)}."
            return out

    EASY_OPS = ("batch_start", "batch_status", "continue")

    def easy_op(self, op, args=None):
        """The plugin's hands-free run: start it, ask where it is, or Continue after a pause."""
        if op not in self.EASY_OPS:
            raise Refused("Unknown step.", 400)
        if not (self.bridge and self.bridge.connected()):
            raise Refused("The plugin's AI helper mode isn't on.")
        clean = {}
        for k in ("style", "hair_type"):
            if isinstance((args or {}).get(k), str):
                clean[k] = args[k][:80]
        for k in ("pause_fit", "pause_thumb", "restart"):
            if isinstance((args or {}).get(k), bool):
                clean[k] = args[k]
        res = self.bridge.command(op, "", timeout=15, args=clean or None)
        self.on_event(f"hands-free run: {op} -> {res.get('message')}")
        return {"ok": bool(res.get("ok")), "message": res.get("message"), "easy": self.bridge.easy}

    FIT_VIEWS = ("three_quarter", "front", "side", "back", "other_side")

    def plugin_fit_view(self, angle=None):
        """Point Studio's 3D view at the dummy's head with the hair on it (showing the dummy if it
        isn't there), so the fit can be checked without selecting anything or pressing F."""
        if not (self.bridge and self.bridge.connected()):
            raise Refused("The plugin's AI helper mode isn't on.")
        if not self.bridge.supports("fit_view"):
            raise Refused("The Studio plugin is too old for fit-view. Noah: click \"Install / update Studio plugin\", "
                          "then restart Studio.")
        angle = angle or "three_quarter"
        if angle not in self.FIT_VIEWS:
            raise Refused("angle must be one of: " + ", ".join(self.FIT_VIEWS) + ".", 400)
        res = self.bridge.command("fit_view", "", timeout=15, args={"angle": angle})
        self.on_event(f"fit view {angle} -> {res.get('message')}")
        return {"ok": bool(res.get("ok")), "message": res.get("message")}

    LEARN_MAX_IDS = 15

    def plugin_learn(self, action="learn", hair_type=None, ids=None):
        """Have the plugin measure public Marketplace hairs by catalog id (it loads each one with
        Roblox's InsertService, never into the place, reads its size and position, and destroys
        it; only the numbers are kept), or show / forget what it learned."""
        if not (self.bridge and self.bridge.connected()):
            raise Refused("The plugin's AI helper mode isn't on.")
        if not self.bridge.supports("learn_hairs"):
            raise Refused("The Studio plugin is too old for learn. Noah: click \"Install / update Studio plugin\", "
                          "then restart Studio.")
        action = action or "learn"
        if action not in ("learn", "show", "reset"):
            raise Refused("action must be learn, show or reset.", 400)
        args = {"action": action}
        if hair_type is not None:
            if not isinstance(hair_type, str) or not re.fullmatch(r"[A-Za-z]{1,40}", hair_type):
                raise Refused("hair_type must be a hair type name like Wolfcut.", 400)
            args["hair_type"] = hair_type
        clean = []
        if action == "learn":
            raw = ids if isinstance(ids, list) else [ids] if ids is not None else []
            for v in raw:
                found = [v] if isinstance(v, int) and not isinstance(v, bool) else re.findall(r"\d{5,16}", str(v))
                for n in found:
                    n = int(n)
                    if n > 0 and n not in clean:
                        clean.append(n)
            if not clean:
                raise Refused("Give catalog ids (numbers or catalog links).", 400)
            if len(clean) > self.LEARN_MAX_IDS:
                raise Refused(f"At most {self.LEARN_MAX_IDS} ids at a time.", 400)
            if not hair_type:
                raise Refused("Say which hair type these hairs are (e.g. Wolfcut).", 400)
            args["ids"] = clean
        res = self.bridge.command("learn_hairs", "", timeout=15, args=args)
        seq = res.get("learn_seq")
        if action == "learn" and res.get("ok") and seq is not None:
            # the plugin measures beside its sync loop and reports in every sync: wait for it
            end = time.monotonic() + 20 + 8 * len(clean)
            while True:
                job = self.bridge.learn or {}
                if job.get("seq") == seq and job.get("state") in ("done", "error"):
                    res = {"ok": job["state"] == "done", "message": job.get("message"), "data": job.get("data")}
                    break
                if time.monotonic() > end:
                    res = {"ok": False, "message": f"Still measuring ({job.get('done', 0)} of {len(clean)} done). "
                           "Run `studioctl learn --show` in a minute to see the result."}
                    break
                self.sleep(0.5)
        self.on_event(f"learn {action} {hair_type or ''} {len(clean)} id(s) -> {(res.get('message') or '').splitlines()[-1:]}")
        return {"ok": bool(res.get("ok")), "message": res.get("message"), "data": res.get("data")}

    def plugin_inspect_thumb(self, title):
        if not (self.bridge and self.bridge.connected()):
            raise Refused("The plugin's AI helper mode isn't on.")
        hit = self.bridge.find(title)
        if not hit:
            raise Refused(f"No item called {title}.", 404)
        res = self.bridge.command("inspect_thumb", hit["title"], item=hit.get("id"))
        return {"ok": bool(res.get("ok")), "message": res.get("message")}

    def plugin_thumb(self, title, change=None, view_only=False):
        """Move an item's thumbnail camera (zoom = distance multiplier, orbit/pitch in degrees, or
        reset), or just point Studio's 3D view through it. The plugin writes ThumbnailCameraValue."""
        if not (self.bridge and self.bridge.connected()):
            raise Refused("The plugin's AI helper mode isn't on.")
        hit = self.bridge.find(title)
        if not hit:
            raise Refused(f"No item called {title}.", 404)
        args = {}
        limits = {"zoom": (0.2, 5.0), "distance": (0.3, 50.0), "orbit": (-180.0, 180.0), "pitch": (-90.0, 90.0)}
        for k, (lo, hi) in limits.items():
            v = (change or {}).get(k)
            if v is None:
                continue
            if isinstance(v, bool) or not isinstance(v, (int, float)) or v != v:
                raise Refused(f"{k} must be a number.", 400)
            args[k] = max(lo, min(hi, float(v)))
        if (change or {}).get("reset") is True:
            args = {"reset": True}
        if not view_only and not args:
            raise Refused("Give zoom, distance, orbit, pitch or reset.", 400)
        op = "thumb_view" if view_only else "thumb_adjust"
        res = self.bridge.command(op, hit["title"], item=hit.get("id"), args=args or None)
        self.on_event(f"thumbnail camera: {hit['title']} {args or 'view'} -> {res.get('message')}")
        return {"ok": bool(res.get("ok")), "message": res.get("message"), "easy": self.bridge.easy}

    def discard_upload(self, wid=None):
        """Close an upload form without uploading: Escape, then Roblox's own "Discard" button (read
        off the screen). Never a click near the fee button."""
        if not hasattr(self.d, "ocr"):
            raise Refused("Windows OCR isn't available here, so I can't find the Discard button.")
        with self._lock:
            self._guard()
            w = self._target_window(wid)
            if w["id"] == 0 or "roblox studio" in (w.get("title") or "").lower():
                raise Refused("That's Studio's main window, not an upload form.", 400)
            before = {x["id"] for x in self.d.studio_windows()}
            self._bring_front(w)
            if not self.d.studio_in_front():
                raise Refused("Roblox Studio isn't the window in front, so I won't press Escape.")
            self.d.press("escape")
            self.on_event(f"discard: Escape in window {w['id']}")
            waited, clicked = 0.0, None
            while waited < 6.0:
                self.sleep(0.3)
                waited += 0.3
                wins = self.d.studio_windows()
                if not any(x["id"] == w["id"] for x in wins):
                    self.pending_uploads.pop(w["id"], None)
                    return {"ok": True, "closed": True, "clicked": clicked}
                if clicked:
                    continue
                pops = [x for x in wins if x["id"] not in before] or [x for x in wins if x["id"] == w["id"]]
                for pw in pops:
                    hits = [r for t, r in (self.d.ocr(pw["rect"]) or []) if "".join(t.lower().split()) == "discard"]
                    if hits:
                        r = max(hits, key=lambda rc: rc[1])  # the button, below the question
                        self._click_screen((r[0] + r[2]) // 2, (r[1] + r[3]) // 2, "left", False, pw)
                        clicked = "Discard"
                        self.on_event("discard: clicked Discard")
                        break
            raise Refused("The upload window is still open after Escape" + (" and Discard" if clicked else "")
                          + ". Take a shot and tell Noah.")

    def await_upload(self, wid, timeout=60):
        """After fill-item left a form (or the Pay & Submit question) for Noah: wait for Roblox's
        answer. Only what appeared since fill-item finished counts. On success the item is marked
        uploaded (plugin + done list). result: uploaded / error / closed / waiting / paused."""
        try:
            wid = int(wid)
        except (TypeError, ValueError):
            raise Refused("Say which upload window (the \"dialog\" fill-item gave).", 400) from None
        rec = self.pending_uploads.get(wid)
        if rec is None:
            raise Refused("fill-item didn't leave that window waiting for an upload.", 404)
        timeout = max(1.0, min(float(timeout), 120.0))
        waited = 0.0
        while waited < timeout:
            if self.paused:
                return {"result": "paused", "waited_s": waited}
            got, said = fillitem.result_pass(self, rec)
            if got == "uploaded":
                self.pending_uploads.pop(wid, None)
                fillitem.mark_uploaded(self, rec["item"])
                self.on_event(f"uploaded: {rec['item']['title']} ({said[:60]})")
                return {"result": "uploaded", "text": said, "title": rec["item"]["title"], "waited_s": waited}
            if got == "error":
                return {"result": "error", "texts": said, "title": rec["item"]["title"], "waited_s": waited}
            if got == "closed":
                self.pending_uploads.pop(wid, None)
                return {"result": "closed", "title": rec["item"]["title"], "waited_s": waited}
            self.sleep(1.0)
            waited += 1.0
        return {"result": "waiting", "title": rec["item"]["title"], "waited_s": waited}

    def wait_for(self, wid=None, texts=None, change=True, timeout=30, shot=False, ocr=None):
        """Block until the window changes, one of `texts` appears (or, read off the screen, one of
        `ocr`), a new Studio window opens, or `timeout` - then report what happened (and one
        screenshot if asked)."""
        timeout = max(1.0, min(float(timeout), 120.0))
        texts = [t.lower() for t in (texts or []) if t]
        ocr = [t.lower() for t in (ocr or []) if isinstance(t, str) and t.strip()]
        if ocr and not hasattr(self.d, "ocr"):
            raise Refused("Windows OCR isn't available here, so I can't read the screen.")
        w = self._target_window(wid)
        before_ids = {x["id"] for x in self._bot_windows()}
        sig = self.d.signature(w["id"], w["rect"]) if change else None
        waited, reason, matched = 0.0, "timeout", None
        while waited < timeout:
            if self.paused:
                reason = "paused"
                break
            self.sleep(0.5)
            waited += 0.5
            wins = self._bot_windows()
            new = [x for x in wins if x["id"] not in before_ids]
            if new:
                reason, matched = "new window", new[0]["title"]
                break
            if not any(x["id"] == w["id"] for x in wins):
                reason = "window closed"
                break
            if texts:
                found = [t for e in (self.d.window_elements(w["id"]) or []) for t in (e.get("name"), e.get("value")) if t]
                found += self.d.popup_texts()
                hit = next((t for t in found if any(k in t.lower() for k in texts)), None)
                if hit:
                    reason, matched = "text", hit
                    break
            if ocr:
                w = self._window(w["id"])  # it may have moved
                if self.d.foreground_id() == w["id"] or w["id"] == 0:  # only read what's really showing
                    read = self.d.ocr(w["rect"])
                    if read is None:
                        raise Refused("Windows OCR isn't available on this PC, so I can't read the screen.")
                    hit = next(((t, r) for t, r in read if any(k in t.lower() for k in ocr)), None)
                    if hit:
                        reason, matched = "text", hit[0]
                        break
            if change and self.d.signature(w["id"], w["rect"]) != sig:
                reason = "changed"
                break
        out = {"reason": reason, "matched": matched, "waited_s": waited, "windows": self._bot_windows()}
        if shot and reason not in ("paused", "window closed"):
            target = wid if reason != "new window" else new[0]["id"]
            try:
                img, scale, sw = self.screenshot(int(target) if target is not None else w["id"])
                out["screenshot"] = {"window": sw["id"], "title": sw["title"], "scale": scale, "format": self.shot_format,
                                     ("png_base64" if self.shot_format == "png" else "jpeg_base64"): base64.b64encode(img).decode()}
            except Refused as e:
                out["screenshot_error"] = str(e)
        return out

    # Noah's live view -----------------------------------------------------------------------
    def live_frame(self, width=1280):
        rect = self.d.screen_rect()
        img, _ = self.d.capture(0, rect, max(320, min(int(width), 2560)), "jpeg")
        return img

    def live_status(self):
        self.tick()
        return {"mode": self.mode, "whole_computer": self.mode == "full" and self.whole,
                "time_left_s": self.time_left(), "budget": self.budget_text(), "paused": self.paused,
                "locked": self.locked, "plugin_connected": bool(self.bridge and self.bridge.connected()),
                "events": list(self.recent_events)}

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

    def mark_done(self, title, plugin=False):
        """plugin=True (the `done` command): also tick Uploaded on the plugin's item, so it isn't
        listed as Ready again."""
        t = (title or "").strip().lower()
        if not t:
            raise Refused("Give the item's title.", 400)
        if plugin and self.bridge and self.bridge.connected():
            hit = self.bridge.find(title)
            if hit:
                self.bridge.command("mark_uploaded", hit["title"], item=hit.get("id"))
                t = (hit.get("title") or t).strip().lower()
        with self._state:
            self.done.add(t)
            done = sorted(self.done)
        self._save_json("done.json", done)
        self.on_event(f"marked done: {title}")
        return {"ok": True, "done": len(self.done)}


CLIENT_PATH = bundle.resource("client/studioctl.py")
CLIENT_SHA = bundle.client_sha()


LIVE_PAGE = """<!doctype html><html><head><meta name=viewport content="width=device-width,initial-scale=1">
<title>Studio Control - live</title><style>
body{margin:0;background:#111;color:#eee;font:14px Segoe UI,system-ui,sans-serif}
#bar{position:sticky;top:0;padding:8px 10px;font-weight:bold;display:flex;gap:10px;align-items:center}
#bar span{flex:1}#stop{background:#c4161c;color:#fff;border:0;padding:10px 18px;font-size:16px;font-weight:bold;border-radius:6px}
img{width:100%;display:block}#log{font:12px Consolas,monospace;padding:8px;white-space:pre-wrap;color:#bbb}
</style></head><body><div id=bar><span id=st>connecting...</span><button id=stop>STOP</button></div>
<img id=v alt="live screen"><div id=log></div><script>
const k=new URLSearchParams(location.search).get('k')||'';const v=document.getElementById('v');
function next(){v.src='/live/frame.jpg?k='+encodeURIComponent(k)+'&t='+Date.now()}
v.onload=()=>setTimeout(next,150);v.onerror=()=>setTimeout(next,1500);next();
async function st(){try{const r=await fetch('/live/status?k='+encodeURIComponent(k));const j=await r.json();
const b=document.getElementById('bar');let t;
if(j.mode=='full'){b.style.background='#c4161c';t='FULL ACCESS'+(j.whole_computer?' (whole computer)':'')+' - '+(j.time_left_s==null?'until turned off':Math.floor(j.time_left_s/60)+':'+String(j.time_left_s%60).padStart(2,'0')+' left')+(j.budget?' - '+j.budget:'')}
else if(j.paused||j.locked){b.style.background='#8a6d00';t=j.paused?'PAUSED':'LOCKED (payment window)'}
else{b.style.background='#2b7a3d';t='NORMAL - the AI fills, you Submit'}
document.getElementById('st').textContent=t;document.getElementById('log').textContent=j.events.slice().reverse().join('\\n')}catch(e){}}
setInterval(st,1000);st();
document.getElementById('stop').onclick=async()=>{await fetch('/live/stop?k='+encodeURIComponent(k),{method:'POST'});st()};
</script></body></html>"""


def make_handler(controller, token, view_key=None):
    token_b = token.encode()
    view_b = (view_key or "").encode()

    def view_ok(q):
        return bool(view_b) and hmac.compare_digest((q.get("k") or "").encode(), view_b)

    class Handler(BaseHTTPRequestHandler):
        server_version = "SecretCoStudioControl/2"

        def log_message(self, fmt, *args):  # keep the console clean; actions are logged by Controller
            log.debug("%s %s", self.address_string(), fmt % args)

        def _send(self, status, body, ctype="application/json", headers=None):
            data = body if isinstance(body, bytes) else json.dumps(body).encode()
            self.send_response(status)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            if CLIENT_SHA:  # lets studioctl.py on a remote AI's computer update itself
                self.send_header("X-Studioctl-Sha256", CLIENT_SHA)
            self.send_header("X-Studio-Control-Version", bundle.VERSION)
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
            try:
                n = int(self.headers.get("Content-Length") or 0)
            except ValueError:
                raise Refused("Bad Content-Length.", 400) from None
            if n < 0 or n > 256 * 1024:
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
            _com_init()  # Windows UI Automation needs COM set up on this (request) thread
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

        def _live(self, url, q, method):
            """Noah's live view: its own view-only key in the link, so it works in a browser."""
            if not view_ok(q):
                self._send(401, {"ok": False, "error": "Open the live link from the Studio Control window."})
                return
            if url.path == "/live" and method == "GET":
                self._send(200, LIVE_PAGE.encode(), "text/html; charset=utf-8")
            elif url.path == "/live/frame.jpg" and method == "GET":
                self._send(200, controller.live_frame(int(q.get("w", 1280))), "image/jpeg")
            elif url.path == "/live/status" and method == "GET":
                self._send(200, controller.live_status())
            elif url.path == "/live/stop" and method == "POST":
                controller.stop()
                self._send(200, {"ok": True})
            else:
                self._send(404, {"ok": False})

        def do_GET(self):
            url = urlparse(self.path)
            q = {k: v[0] for k, v in parse_qs(url.query).items()}
            if url.path.startswith("/live"):
                self._run(lambda: self._live(url, q, "GET"))
                return
            if not self._authed():
                return

            def go():
                if url.path == "/status":
                    self._send(200, controller.status())
                elif url.path == "/windows":
                    self._send(200, {"windows": controller.windows()})
                elif url.path == "/screenshot":
                    fmt = q.get("format") if q.get("format") in ("png", "jpeg") else controller.shot_format
                    img, scale, w = controller.screenshot(int(q["window"]), q.get("max_width"), fmt)
                    self._send(200, img, "image/" + fmt, {"X-Scale": f"{scale:.6f}", "X-Window-Title": json.dumps(w["title"])})
                elif url.path == "/items":
                    self._send(200, controller.items())
                elif url.path == "/text":
                    self._send(200, controller.window_text(int(q["window"])))
                elif url.path == "/list":
                    self._send(200, controller.upload_list())
                elif url.path == "/client":
                    with open(CLIENT_PATH, "rb") as f:
                        self._send(200, f.read(), "text/x-python; charset=utf-8")
                else:
                    self._send(404, {"ok": False, "error": "Unknown path."})

            self._run(go)

        def do_POST(self):
            url = urlparse(self.path)
            path = url.path
            if path.startswith("/live"):
                q = {k: v[0] for k, v in parse_qs(url.query).items()}
                self._run(lambda: self._live(url, q, "POST"))
                return
            if not self._authed():
                return

            def go():
                b = self._body()
                if path == "/focus":
                    self._send(200, controller.focus(int(b["window"])))
                elif path == "/click":
                    self._send(200, controller.click(int(b["window"]), b["x"], b["y"], b.get("button", "left"), b.get("double", False)))
                elif path == "/click-text":
                    self._send(200, controller.click_text(b.get("window"), b.get("text"), b.get("button", "left"),
                                                          b.get("double", False), b.get("nth")))
                elif path == "/scroll":
                    self._send(200, controller.scroll(int(b["window"]), b["x"], b["y"], b.get("clicks", -3)))
                elif path == "/type":
                    self._send(200, controller.type_text(b.get("text"), b.get("window")))
                elif path == "/key":
                    self._send(200, controller.key(b.get("key"), b.get("window")))
                elif path == "/select":
                    self._send(200, controller.select(int(b["window"]), b.get("label"), b.get("option"), b.get("at")))
                elif path == "/batch":
                    self._send(200, controller.batch(b.get("steps"), b.get("shot")))
                elif path == "/fill-item":
                    self._send(200, controller.fill_item(b.get("title"), b.get("submit", False), b.get("stop_at_confirm", False)))
                elif path == "/wait":
                    self._send(200, controller.wait_for(b.get("window"), b.get("texts"), b.get("change", True), b.get("timeout", 30), b.get("shot", False), b.get("ocr")))
                elif path == "/done":
                    self._send(200, controller.mark_done(b.get("title"), plugin=True))
                elif path == "/pick":
                    self._send(200, controller.pick_files(b.get("kind"), b.get("folder"), b.get("files"), b.get("all", False)))
                elif path == "/easy":
                    self._send(200, controller.easy_op(b.get("op"), b.get("args")))
                elif path == "/fit-view":
                    self._send(200, controller.plugin_fit_view(b.get("angle")))
                elif path == "/learn":
                    self._send(200, controller.plugin_learn(b.get("action"), b.get("hair_type"), b.get("ids")))
                elif path == "/thumb-info":
                    self._send(200, controller.plugin_inspect_thumb(b.get("title")))
                elif path == "/thumb":
                    self._send(200, controller.plugin_thumb(b.get("title"), b, bool(b.get("view_only"))))
                elif path == "/discard":
                    self._send(200, controller.discard_upload(b.get("window")))
                elif path == "/await-upload":
                    self._send(200, controller.await_upload(b.get("window"), b.get("timeout", 60)))
                else:
                    self._send(404, {"ok": False, "error": "Unknown path."})

            self._run(go)

    return Handler


class _Server(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = False  # Windows: never share the port with an old, dead server

    def get_request(self):
        sock, addr = super().get_request()
        sock.settimeout(600)  # a client that stops sending can't hold a thread forever
        return sock, addr


def serve(controller, token, host, port, view_key=None):
    return _Server((host, port), make_handler(controller, token, view_key))
