"""Bridge between the Studio plugin's "AI helper mode" and Studio Control.

Local only: it listens on 127.0.0.1 (this PC), never on Tailscale, and has no screen access.
The plugin polls it about once a second:

  POST /plugin/sync    {"items": [...], "selected": "Title"|null}
       -> {"commands": [{"id": 1, "op": "select"|"prep"|"mark_uploaded", "title": "..."}]}
  POST /plugin/result  {"id": 1, "ok": true, "message": "...", "item": {...}?}

Studio Control uses it so Grok Bot can see every item's status and problems as cheap text,
and so fill-item can select the right item in Studio before opening Save to Roblox.
"""

import json
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PLUGIN_TIMEOUT = 5.0  # seconds without a sync = plugin not connected


class Bridge:
    def __init__(self, clock=time.monotonic):
        self.clock = clock
        self.items = []
        self.selected = None
        self.selected_id = None
        self.last_sync = None
        self._next_id = 1
        self._pending = []
        self._results = {}
        self._cancelled = set()
        self._cv = threading.Condition()
        self.easy = None  # the easy screen's hands-free run, as the plugin last reported it
        self.learn = None  # the plugin's last learn_hairs run: {seq, state, done, total, message, data}
        self.copies = {}  # plugin copy -> {"at", "version", "ops"}: Studio may load two copies


    def connected(self):
        return self.last_sync is not None and self.clock() - self.last_sync < PLUGIN_TIMEOUT

    # plugin side --------------------------------------------------------------------------
    def _live_copies(self):
        now = self.clock()
        return {k: v for k, v in self.copies.items() if now - v["at"] < PLUGIN_TIMEOUT}

    def plugin_info(self):
        """Which copies of the plugin are talking to us, and a warning if that's a problem."""
        with self._cv:
            live = self._live_copies()
        versions = sorted({v["version"] or "old (before 1.14)" for v in live.values()})
        warn = None
        if len(live) > 1:
            warn = ("Studio is running " + str(len(live)) + " copies of the Secret Co plugin (" + ", ".join(versions)
                    + "). Noah: in Studio's Plugins folder keep only SecretCoUGCSetup.rbxmx, delete the other copies, "
                    "then restart Studio.")
        elif live and not next(iter(live.values()))["ops"]:
            warn = ("The Studio plugin is an old version (it can't open Save to Roblox itself). Noah: click "
                    "\"Install / update Studio plugin\" in Studio Control, then restart Studio.")
        return {"copies": len(live), "versions": versions, "warning": warn}

    def supports(self, op):
        """Does the plugin copy talking to us know this command? (an older copy doesn't)"""
        with self._cv:
            return any(op in (v["ops"] or []) for v in self._live_copies().values())

    def sync(self, data):
        with self._cv:
            ops = data.get("ops") if isinstance(data.get("ops"), list) else None
            key = str(data.get("instance") or "old")
            self.copies[key] = {"at": self.clock(), "version": data.get("plugin_version") if ops else None, "ops": ops}
            if not ops and any(v["ops"] for k, v in self._live_copies().items() if k != key):
                # an older copy of the plugin is loaded next to a newer one: the newer one does the work
                return {"commands": []}
            items = data.get("items")
            if isinstance(items, list):
                self.items = [i for i in items if isinstance(i, dict)][:500]
            self.easy = data.get("easy") if isinstance(data.get("easy"), dict) else None
            self.learn = data.get("learn") if isinstance(data.get("learn"), dict) else None
            self.selected = data.get("selected")
            self.selected_id = data.get("selected_id")
            self.last_sync = self.clock()
            cmds, self._pending = self._pending, []
            self._cv.notify_all()
            return {"commands": cmds}

    def result(self, data):
        with self._cv:
            cid = data.get("id")
            if cid in self._cancelled:  # answered too late: whoever asked has moved on
                self._cancelled.discard(cid)
                return {"ok": True}
            self._results[cid] = data
            self._cv.notify_all()
        return {"ok": True}

    # Studio Control side --------------------------------------------------------------------
    def command(self, op, title, timeout=8.0, wait=None, item=None, args=None):
        """Queue a command for the plugin and wait for its answer. Returns the result dict."""
        if not self.connected():
            return {"ok": False, "message": "The plugin's AI helper mode isn't on (Studio > Secret Co UGC Setup > tick \"AI helper mode\")."}
        with self._cv:
            cid = self._next_id
            self._next_id += 1
            cmd = {"id": cid, "op": op, "title": title}
            if item:
                cmd["item"] = item  # the plugin's unique id: exact even when names repeat
            if args:
                cmd["args"] = args
            self._pending.append(cmd)
            end = self.clock() + timeout
            while cid not in self._results:
                left = end - self.clock()
                if left <= 0:
                    queued = any(c["id"] == cid for c in self._pending)
                    self._pending = [c for c in self._pending if c["id"] != cid]
                    if not queued:  # the plugin already took it: drop its late answer
                        self._cancelled.add(cid)
                    return {"ok": False, "message": "The plugin didn't answer in time. Is Studio busy?"}
                (wait or self._cv.wait)(min(left, 0.5))
            return self._results.pop(cid)

    def find_all(self, title_or_id):
        t = (title_or_id or "").strip().lower()
        by_id = [i for i in self.items if (i.get("id") or "").lower() == t]
        if by_id:
            return by_id
        return [i for i in self.items if (i.get("title") or "").strip().lower() == t]

    def find(self, title_or_id):
        hits = self.find_all(title_or_id)
        return hits[0] if hits else None


def make_handler(bridge):
    class Handler(BaseHTTPRequestHandler):
        server_version = "SecretCoBridge/1"

        def log_message(self, fmt, *args):
            pass

        def _send(self, status, body):
            data = json.dumps(body).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_POST(self):
            if self.client_address[0] not in ("127.0.0.1", "::1"):
                self._send(403, {"error": "local only"})
                return
            # Only the Studio plugin talks here. A web page in a browser always sends an Origin
            # header (and can't send application/json without asking first), so it's refused.
            if self.headers.get("Origin") or "application/json" not in (self.headers.get("Content-Type") or ""):
                self._send(403, {"error": "plugin only"})
                return
            try:
                n = int(self.headers.get("Content-Length") or 0)
            except ValueError:
                n = -1
            if n < 0 or n > 2 * 1024 * 1024:
                self._send(413, {"error": "too big"})
                return
            try:
                data = json.loads(self.rfile.read(n) or b"{}")
            except ValueError:
                self._send(400, {"error": "bad json"})
                return
            if self.path == "/plugin/sync":
                self._send(200, bridge.sync(data))
            elif self.path == "/plugin/result":
                self._send(200, bridge.result(data))
            else:
                self._send(404, {"error": "unknown"})

        def do_GET(self):
            if self.path == "/plugin/ping":
                self._send(200, {"ok": True, "app": "Secret Co Studio Control"})
            else:
                self._send(404, {"error": "unknown"})

    return Handler


def serve(bridge, port):
    httpd = ThreadingHTTPServer(("127.0.0.1", port), make_handler(bridge))
    httpd.daemon_threads = True
    return httpd
