#!/usr/bin/env python3
"""studioctl - control Roblox Studio on Noah's PC through Secret Co Studio Control.

Runs on the AI's Linux computer. Python 3.8+, no extra packages.

  studioctl setup http://100.x.y.z:8765 KEY   save the address and key (once)
  studioctl status                           rules, pause/lock state, Studio's windows
  studioctl windows                          list Studio's windows (id, title, size)
CHEAPEST WAY TO WORK: `items` (text), then `fill-item "Title"` - it does the whole form on Noah's
PC and answers in one line. Use `text` before `shot`; screenshots cost the most.

  studioctl items                            every item: title, status (Ready / Needs fix), problems
  studioctl fill-item "Title" [--submit] [--shot]   (or the item's id from `items`, e.g. item-3)
                                             fill that item's whole Save to Roblox form on the PC.
                                             --submit only works in Full Access (Noah turns it on).
  studioctl pick --mesh PATH | --textures FOLDER [--files a.png,b.png]
                                             load files into the plugin through Studio's own file
                                             picker (only from Noah's allowed folders)
  studioctl batch-hair --style NAME --type TYPE [--mesh PATH] [--textures FOLDER [--files ...]]
                 [--no-pause-fit] [--pause-thumb] [--then stop|fill|stop-at-confirm|submit] [--limit N] [--restart]
                                             one hair in every color: make them all, wait for Noah to
                                             check the fit (he clicks Continue, or you run `continue`).
                                             No --mesh: uses the style's existing master hair, else the
                                             hair selected in Studio. A run already going is followed,
                                             not restarted (unless --restart).
  studioctl batch-status [--follow]          where the hands-free run is (--follow: until it's done)
  studioctl continue                         after Noah says the fit/thumbnail is right
  studioctl thumb-info "Title"               what an item's thumbnail looks like inside (and how much
                                             of the picture the hair fills at FOV 20/32/50/70)
  studioctl thumb "Title" [--zoom 0.8] [--distance 1.9] [--orbit 15] [--pitch -5] [--reset] [--shot]
                                             move its thumbnail camera: zoom = distance x (0.8 =
                                             closer), distance = studs from the hair's middle,
                                             orbit/pitch in degrees (pitch + = higher). --shot:
                                             then show it in the 3D view and take a screenshot.
                                             At a --pause-thumb pause, `continue` copies it to
                                             every color.
  studioctl thumb-view "Title" [--shot]      point Studio's 3D view through its thumbnail camera
                                             (--shot: and take a screenshot; the thumbnail is the
                                             square in the middle of the 3D view, full height)
  studioctl fit-view [--angle three_quarter|front|side|back|other_side] [--shot]
                                             point Studio's 3D view at the dummy's head wearing the
                                             hair (only the camera moves; nothing is selected, no F).
                                             --shot: and screenshot Studio's main window.
  studioctl learn --type Wolfcut ID [ID ...]  measure public Marketplace hairs of that type (ids or
                                             catalog links, at most 15 at a time). The plugin loads
                                             each with Roblox's InsertService (never into the place),
                                             keeps only its size/position numbers, and destroys it.
                                             From 3 hairs of a type on, auto-fit starts from their
                                             medians (a remembered tweak still applies on top).
  studioctl learn --show [--type T] [--json]  what was learned per type (and the built-in numbers)
  studioctl learn --reset [--type T]          forget the learned numbers (all types, or one)
  studioctl discard --window ID                close an upload form without uploading (Escape, Discard)
  studioctl selftest ["Title"]               Noah's one-command check: plugin, thumbnail, fill the first
                                             Ready item's form, read its fields back, then close it
                                             WITHOUT uploading. PASS/FAIL per line, RESULT at the end.
  studioctl run-all [--submit [--stop-at-confirm]] [--limit N]
                                             fill-item every Ready item in turn; one JSON line each
                                             (with step times). Without --submit it waits for Noah
                                             to submit each one before starting the next.
  studioctl wait [--window ID] [--text "uploaded" --text "error" ...] [--ocr "Validation Succeeded"]
                 [--no-change] [--timeout 60] [--shot]
                                             wait until the window changes / a text appears / a new
                                             window opens, instead of taking screenshots over and over
  studioctl shot [--window ID] [--max-width 1000] [--png]
                                             screenshot (JPEG, 1000 px by default) -> prints the path
  studioctl click X Y [--window ID] [--right] [--double]
                                             X Y = pixels in the latest screenshot of that window
  studioctl click --at-ocr "Save to Roblox" [--window ID] [--nth N]
                                             read the window and click that text (no shot needed)
  studioctl scroll X Y CLICKS [--window ID]  negative CLICKS scrolls down
  studioctl type "text"   (or: studioctl type --file desc.txt)
  studioctl key tab                          allowed keys: see `status`
  studioctl select "Creator" "Secret Co" [--window ID] [--at X Y]
                                             open a dropdown and pick an option by its text
                                             (--at = where the dropdown is, for the OCR fallback)
  studioctl text [--window ID] [--all]       the window's labels, fields, values, errors, buttons
                                             (with x/y to click, in screenshot pixels)
  studioctl batch steps.json [--shot-window ID] [--max-width N]
                                             run many steps in ONE request, get ONE screenshot.
                                             steps.json: [{"action": "click", "x": 10, "y": 20},
                                               {"action": "type", "text": "..."}, {"action": "key", "key": "tab"},
                                               {"action": "select", "label": "Creator", "option": "Secret Co"},
                                               {"action": "scroll", "x": 1, "y": 2, "clicks": -3},
                                               {"action": "wait", "seconds": 1}, {"action": "focus", "window": ID}]
                                             (or {"steps": [...], "shot": {"window": ID}}; "-" reads stdin).
                                             Stops at the first refused/failed step.
  studioctl focus [--window ID]              bring that Studio window to the front
  studioctl list                             the upload list (titles, descriptions, done flags)
  studioctl done "Item title"                mark an item handled

--window defaults to the window of your latest `shot`. If no window was shot yet, `shot`
picks the window in front (or the biggest one).
Exit code 0 = ok, 2 = refused by the safety rules (read the message), 1 = other error.
"""

import argparse
import base64
import json
import ntpath
import os
import re
import sys
import time
import urllib.error
import urllib.request

FROZEN = bool(getattr(sys, "frozen", False))  # studioctl.exe (made by Studio Control for Claude Code)
HOME_DIR = os.path.dirname(os.path.abspath(sys.executable if FROZEN else __file__))
# Settings: next to studioctl.exe when Studio Control set it up (Claude Code folder), else ~/.studioctl.json
_LOCAL_CONF = os.path.join(HOME_DIR, "studioctl.json")
CONF = os.environ.get("STUDIOCTL_CONF") or (_LOCAL_CONF if os.path.exists(_LOCAL_CONF) else os.path.expanduser("~/.studioctl.json"))
SHOTS = os.environ.get("STUDIOCTL_SHOTS") or (
    os.path.join(HOME_DIR, "shots") if os.path.exists(_LOCAL_CONF)
    else "/workspace/studio-shots" if os.path.isdir("/workspace") else os.path.expanduser("~/studio-shots")
)

# Windows consoles default to an old code page: never crash printing a ✓ or an emoji in a title.
for _stream in (sys.stdout, sys.stderr):
    try:
        _stream.reconfigure(encoding="utf-8", errors="replace")
    except Exception:  # noqa: BLE001
        pass


def load_conf():
    conf = {}
    if os.path.exists(CONF):
        with open(CONF, "r", encoding="utf-8") as f:
            conf = json.load(f)
    url = os.environ.get("STUDIO_CONTROL_URL") or conf.get("url")
    key = os.environ.get("STUDIO_CONTROL_KEY") or conf.get("key")
    if not url or not key:
        sys.exit("Not set up. Run: studioctl setup http://<address>:8765 <key>  (on Noah's PC: http://127.0.0.1:8765)")
    return conf, url.rstrip("/"), key


def save_conf(conf):
    with open(CONF, "w", encoding="utf-8") as f:
        json.dump(conf, f, indent=2)
    try:
        os.chmod(CONF, 0o600)
    except OSError:
        pass


class Refused(Exception):
    pass


class Failed(Exception):
    """Not a safety refusal: a bad request or a problem on Noah's PC (exit code 1)."""


# studioctl.exe is kept up to date by Studio Control itself, so only the .py updates itself.
AUTO_UPDATE = os.environ.get("STUDIOCTL_NO_UPDATE") != "1" and not FROZEN
_update_checked = False


def _self_update(url, key, want_sha):
    """Studio Control on Noah's PC has a newer studioctl: fetch it and replace this file."""
    global _update_checked
    if _update_checked or not AUTO_UPDATE or not want_sha:
        return
    _update_checked = True
    import hashlib
    me = os.path.realpath(__file__)  # a symlink: update the real file
    tmp = me + ".new"
    try:
        with open(me, "rb") as f:
            if hashlib.sha256(f.read()).hexdigest() == want_sha:
                return
        req = urllib.request.Request(url + "/client")
        req.add_header("Authorization", "Bearer " + key)
        with urllib.request.urlopen(req, timeout=30) as r:
            new = r.read()
        if hashlib.sha256(new).hexdigest() != want_sha:
            return
        with open(tmp, "wb") as f:
            f.write(new)
        try:
            os.chmod(tmp, os.stat(me).st_mode)  # keep it runnable (./studioctl)
        except OSError:
            pass
        os.replace(tmp, me)
        print("(studioctl updated itself to match Studio Control on Noah's PC - new commands may be in --help)", file=sys.stderr)
    except (OSError, urllib.error.URLError, TimeoutError):
        pass
    finally:
        if os.path.exists(tmp):
            try:
                os.remove(tmp)
            except OSError:
                pass


def call(url, key, method, path, body=None, timeout=30):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url + path, data=data, method=method)
    req.add_header("Authorization", "Bearer " + key)
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            out = r.status, dict(r.headers), r.read()
        _self_update(url, key, out[1].get("X-Studioctl-Sha256"))
        return out
    except urllib.error.HTTPError as e:
        raw = e.read()
        refused = False
        try:
            body = json.loads(raw)
            refused = isinstance(body, dict) and bool(body.get("refused"))
            msg = (body.get("refused") or body.get("error")) if isinstance(body, dict) else None
            msg = msg or raw.decode(errors="replace")
        except ValueError:
            msg = raw.decode(errors="replace")
        if e.code in (401,):
            raise SystemExit("Wrong key. Ask Noah for the current key, then run studioctl setup again.")
        if refused or e.code in (403, 404, 409, 423, 429):  # the safety rules / state said no
            raise Refused(f"REFUSED ({e.code}): {msg}")
        raise Failed(f"FAILED ({e.code}): {msg}")
    except (TimeoutError, OSError) as e:
        if isinstance(e, urllib.error.URLError) and not isinstance(getattr(e, "reason", None), TimeoutError):
            raise SystemExit(f"Can't reach Noah's PC ({e.reason}). Is Studio Control running there"
                             + (", and is Tailscale connected on both sides?" if "127.0.0.1" not in url else "?")) from None
        raise SystemExit(f"No answer within {timeout} s. It may still be working on Noah's PC: run `status`, then `text` or `shot` to see where it got to.") from None
    except urllib.error.URLError as e:
        raise SystemExit(f"Can't reach Noah's PC ({e.reason}). Is Studio Control running there, and is Tailscale connected on both sides?")


def get_json(url, key, path):
    return json.loads(call(url, key, "GET", path)[2])


LONG_TIMEOUT = 600  # fill-item / wait / batch can take minutes on a busy PC


def post(url, key, path, body, timeout=30):
    return json.loads(call(url, key, "POST", path, body, timeout=timeout)[2])


def _wait_for_noah(url, key, dialog, limit):
    """After a filled form (or an open Pay & Submit question): wait for Roblox's answer. Studio
    Control marks the item uploaded itself when it sees success. Returns (result, detail)."""
    start = time.time()
    while time.time() - start < limit:
        r = post(url, key, "/await-upload", {"window": dialog, "timeout": min(120, max(1, limit - (time.time() - start)))},
                 timeout=LONG_TIMEOUT)
        if r["result"] == "waiting":
            continue
        if r["result"] == "paused":
            raise Refused("Noah paused remote control.")
        return r["result"], r.get("text") or "; ".join(r.get("texts") or [])
    return "timeout", ""


def pick(url, key, mesh, textures, files):
    if mesh:
        folder, name = ntpath.split(mesh)  # a Windows path (Noah's PC), whatever this runs on
        body = {"kind": "mesh", "folder": folder, "files": [name]}
    else:
        names = [f.strip() for f in (files or "").split(",") if f.strip()]
        body = {"kind": "textures", "folder": textures, "files": names, "all": not names}
    return post(url, key, "/pick", body, timeout=LONG_TIMEOUT)


def _line(event, t0, **kw):
    print(json.dumps({"event": event, "t": round(time.time() - t0, 1), **kw}, ensure_ascii=False))
    sys.stdout.flush()


BATCH_ACTIVE = ("making", "fitting", "awaiting_fit", "awaiting_thumb")


def _batch_status(url, key):
    return post(url, key, "/easy", {"op": "batch_status"}).get("easy") or {}


def follow_batch(url, key, t0, wait):
    """Print one JSON line each time the plugin's hands-free run changes stage, until it's done.
    Returns 0 when done, 2 when it stopped or Noah didn't answer in time."""
    last, since, beat = None, time.time(), time.time()
    while True:
        e = _batch_status(url, key)
        stage = e.get("stage")
        if stage != last:
            extra = {"thumb_view": e.get("thumb_view")} if stage == "awaiting_thumb" else {}
            fit = e.get("fit")
            if fit and stage in ("awaiting_fit", "fitting", "awaiting_thumb", "done"):
                extra["fit"] = fit  # never resized: size_before == size_after unless "resized" says otherwise
            _line(stage or "unknown", t0, message=e.get("message"), made=e.get("made"), **extra)
            if fit and fit.get("resized") and stage in ("awaiting_fit", "done"):
                print(f"SIZE CHANGED: the hair went from {fit.get('size_before')} to {fit.get('size_after')}. "
                      "Auto-fit must never resize Noah's hair: tell Claude.")
            last, since, beat = stage, time.time(), time.time()
        if stage == "done":
            return 0
        if stage in ("error", "idle", None):
            print("STOPPED: " + str(e.get("message") or "no run going"))
            return 2
        if stage and stage.startswith("awaiting"):
            if time.time() - since > wait:
                print(f"STOPPED: still waiting for Noah after {int(wait)} s ({stage}). Run `studioctl continue` "
                      "when he says it's right, then `studioctl batch-status --follow`.")
                return 2
            if time.time() - beat > 60:
                _line("still_waiting", t0, stage=stage, waited_s=int(time.time() - since))
                beat = time.time()
        time.sleep(2)


def _then(conf, url, key, a):
    if a.then == "stop":
        return 0
    a2 = argparse.Namespace(submit=a.then in ("submit", "stop-at-confirm"), stop_at_confirm=a.then == "stop-at-confirm",
                            limit=a.limit, wait_each=900)
    return run_all(conf, url, key, a2)


def batch_hair(conf, url, key, a):
    """One hair, every color: load the files, make everything, wait at the fit (and thumbnail)
    pause for Noah, then hand over to run-all. One JSON line per step. If a run is already going
    (or waiting for Noah), follow it instead of starting over, unless --restart."""
    t0 = time.time()
    e = _batch_status(url, key)
    stage = e.get("stage")
    if stage in BATCH_ACTIVE:
        busy = stage in ("making", "fitting")  # can't be restarted half way: follow it
        other = a.mesh or a.textures or (e.get("style") and a.style and e.get("style") != a.style)
        if a.restart and not busy:
            pass  # waiting for Noah: start over below
        elif other:
            print(f"STOPPED: a run for {e.get('style')} is already {'going' if busy else 'waiting for Noah'} ({stage}). "
                  + ("Wait for it (`batch-status --follow`), then ask again." if busy else
                     "Finish it (`continue`, then `batch-status --follow`) or start over with --restart."))
            return 2
        else:
            _line("attached", t0, stage=stage, style=e.get("style"),
                  note=("It's " + stage + " and can't be restarted half way: following it." if a.restart else
                        "A run is already going: following it, not starting over (--restart starts over)."))
            rc = follow_batch(url, key, t0, a.wait)
            return rc if rc else _then(conf, url, key, a)
    if a.mesh:
        r = pick(url, key, a.mesh, None, None)
        _line("mesh_loaded", t0, ok=r.get("ok"), files=r.get("loaded"), error=r.get("error"))
        if not r.get("ok"):
            return 2
    def load_textures(folder, files, step):
        r = pick(url, key, None, folder, files)
        _line(step, t0, ok=r.get("ok"), folder=folder, count=len(r.get("loaded") or []), files=r.get("loaded"),
              warning=r.get("warning"), error=r.get("error"))
        if r.get("ok"):
            conf["last_textures"] = folder  # only a folder that worked
            conf["last_texture_files"] = files or None
            save_conf(conf)
        return bool(r.get("ok"))

    if a.textures:
        if not load_textures(a.textures, a.files, "textures_loaded"):
            return 2
    elif not e.get("textures") and conf.get("last_textures"):
        # Studio forgets picked files when the plugin reloads: load the last folder again by itself
        if not load_textures(conf["last_textures"], conf.get("last_texture_files"), "textures_reloaded"):
            print(f"STOPPED: couldn't load the last textures folder again ({conf['last_textures']}). "
                  "Give --textures FOLDER.")
            return 2

    def start():
        r = post(url, key, "/easy", {"op": "batch_start", "args": {"style": a.style, "hair_type": a.type,
                                                                   "pause_fit": not a.no_pause_fit, "pause_thumb": a.pause_thumb,
                                                                   "restart": bool(a.restart)}})
        _line("started", t0, ok=r["ok"], message=r["message"])
        return r
    r = start()
    if not r["ok"] and "No textures" in str(r["message"]) and not a.textures and conf.get("last_textures"):
        # the plugin had textures listed but lost the files (e.g. it reloaded): load them again, once
        if load_textures(conf["last_textures"], conf.get("last_texture_files"), "textures_reloaded"):
            r = start()
    if not r["ok"]:
        if "No textures" in str(r["message"]):
            print("HINT: give the folder once with --textures FOLDER; after that batch-hair remembers it.")
        return 2
    time.sleep(1)
    rc = follow_batch(url, key, t0, a.wait)
    return rc if rc else _then(conf, url, key, a)


def selftest(conf, url, key, a):
    """One command for Noah's check: plugin, thumbnail, then fill the first Ready item's upload
    form, read Asset Type, Title, Description and Creator back (Content Type counts as right when
    the hair categories showed), and close the form WITHOUT uploading. PASS/FAIL per line, and
    always a RESULT line at the end."""
    results = []

    def line(name, ok, detail=""):
        results.append(ok)
        print(f"{'PASS' if ok else 'FAIL'}  {name}" + (f"  ({detail})" if detail else ""))
        sys.stdout.flush()
    try:
        _selftest_body(url, key, a, line)
    except (Refused, Failed, KeyError, ValueError, OSError) as e:
        line("step refused or failed", False, str(e) or type(e).__name__)
    ok = bool(results) and all(results)
    print("RESULT: " + ("PASS" if ok else "FAIL"))
    return 0 if ok else 2


def _selftest_body(url, key, a, line):
    st = get_json(url, key, "/status")
    plug = st.get("plugin") or {}
    want_v = st.get("version")
    vers = plug.get("versions") or []
    current = want_v in (None, "", "dev") or "dev" in vers or vers == [want_v]
    line("plugin connected, one copy, current", plug.get("copies") == 1 and not plug.get("warning") and current,
         f"version {', '.join(vers or ['none'])}"
         + ("" if current else f"; Studio Control is {want_v}: click Install / update Studio plugin, then restart Studio")
         + (f"; {plug.get('warning')}" if plug.get("warning") else ""))
    items = get_json(url, key, "/items")["items"]
    todo = [it for it in items if it.get("id") and (it.get("status") or "").lower() == "ready"
            and not (it.get("uploaded") or it.get("done"))]
    if a.title:
        todo = [it for it in items if it.get("id") and a.title in (it.get("id"), it.get("title"))]
    if not todo:
        line("a Ready item to test with", False, "none: make one first (batch-hair), or give its title"
             + (" (items need an id: turn on the plugin's AI helper mode)" if a.title else ""))
        return
    it = todo[0]
    print(f"testing with {it.get('title')} ({it['id']}) - nothing gets uploaded")
    sys.stdout.flush()
    try:
        info = post(url, key, "/thumb-info", {"title": it["id"]})
    except (Refused, Failed) as e:
        info = {"message": str(e)}
    m = re.search(r"FOV 70: fills (\d+)%", str(info.get("message")))
    fill = int(m.group(1)) if m else None
    line("automatic thumbnail framed (70-95% at Roblox's FOV 70)", fill is not None and 70 <= fill <= 95,
         f"fills {fill}%" if fill is not None else str(info.get("message"))[:80])
    t0 = time.time()
    try:
        r = post(url, key, "/fill-item", {"title": it["id"], "submit": False}, timeout=LONG_TIMEOUT)
    except (Refused, Failed) as e:
        r = {"ok": False, "stage": "fill", "message": str(e)}
    line("fill-item opened and filled the upload form", bool(r.get("ok")),
         f"{round(time.time() - t0)} s" + ("" if r.get("ok") else f"; {r.get('message')}"))
    for fr in r.get("fields") or []:
        line(f"  {fr['field']}", fr["ok"], f"wants \"{fr['want'][:40]}\", shows \"{fr['shows'][:40]}\""
             + (f"; {fr['note']}" if fr.get("note") else ""))
    stage = r.get("stage")
    if stage in ("item", "prep", "open"):
        line("closed the form without uploading", True, "the form never opened")
        return
    if not (r.get("ok") or stage == "check"):
        # fill stopped part-way: a list may still be open, and closing the window could press
        # Escape on it. Leave it to Noah.
        line("closed the form without uploading", False,
             "fill stopped part-way (a list may be open): Noah, close the form by hand with its Cancel button")
        return
    dialog = r.get("dialog")
    if dialog is None:
        wins = get_json(url, key, "/windows")["windows"]
        forms = [w for w in wins if any(k in (w.get("title") or "").lower() for k in ("asset configuration", "save to roblox"))]
        dialog = forms[0]["id"] if forms else None
    if dialog is None:
        line("closed the form without uploading", False, "couldn't find the form window")
        return
    try:
        d = post(url, key, "/discard", {"window": dialog})
    except (Refused, Failed) as e:
        d = {"ok": False, "message": str(e)}
    line("closed the form without uploading", bool(d.get("ok")), "" if d.get("ok") else str(d.get("message")))


def learn(url, key, a):
    """studioctl learn: measure Marketplace hairs, or show / forget what was learned."""
    action = "show" if a.show else "reset" if a.reset else "learn"
    if action == "learn" and not (a.ids and a.hair_type):
        print("Give the hair type and catalog ids: studioctl learn --type Wolfcut 123456 234567 345678")
        return 1
    if action != "learn" and a.ids:
        print("--show and --reset take no ids.")
        return 1
    body = {"action": action}
    if a.hair_type:
        body["hair_type"] = a.hair_type
    if action == "learn":
        body["ids"] = a.ids
    r = post(url, key, "/learn", body, timeout=30 + 10 * max(1, len(a.ids)))
    if a.json:
        print(json.dumps({"ok": r.get("ok"), "message": r.get("message"), "data": r.get("data")}, ensure_ascii=False, indent=1))
    else:
        print(("" if r.get("ok") else "NOT DONE: ") + str(r.get("message")))
    return 0 if r.get("ok") else 2


def run_all(conf, url, key, a):
    """fill-item for every Ready item, one after the other. Prints one JSON line per item (with
    each step's time in seconds) and stops at the first problem."""
    items = get_json(url, key, "/items")["items"]
    todo = [it for it in items if it.get("id") and (it.get("status") or "").lower() == "ready"
            and not (it.get("uploaded") or it.get("done"))]
    if a.limit:
        todo = todo[:max(0, a.limit)]
    print(f"{len(todo)} Ready item(s) to do" + (" (submit on)" if a.submit else " (Noah clicks the fee button for each)"))
    sys.stdout.flush()
    for n, it in enumerate(todo, 1):
        r = post(url, key, "/fill-item", {"title": it["id"], "submit": a.submit, "stop_at_confirm": a.stop_at_confirm},
                 timeout=LONG_TIMEOUT)
        times = r.get("step_times") or []
        line = {"n": n, "of": len(todo), "id": it["id"], "title": it.get("title"), "ok": r["ok"], "stage": r["stage"],
                "detail": r.get("detail"), "message": r["message"], "seconds": r.get("seconds"),
                "steps": [{"t": times[i] if i < len(times) else None, "step": st} for i, st in enumerate(r.get("steps") or [])]}
        print(json.dumps(line, ensure_ascii=False))
        sys.stdout.flush()
        if not r["ok"]:
            print(f"STOPPED at {it.get('title')}: {r['message']}")
            return 2
        if r["stage"] == "submitted_unconfirmed":
            print(f"STOPPED: I submitted {it.get('title')} but didn't see Roblox confirm it. Check with Noah before going on.")
            return 2
        if r["stage"] in ("filled", "confirm_open") and r.get("dialog") is not None:
            print(f"waiting for Noah to finish {it.get('title')} (up to {int(a.wait_each)} s)...")
            sys.stdout.flush()
            got, said = _wait_for_noah(url, key, r["dialog"], a.wait_each)
            if got != "uploaded":
                why = {"closed": "closed without a success message", "error": f"shows an error: {said}",
                       "timeout": "is still open"}.get(got, got)
                print(f"STOPPED: the upload window for {it.get('title')} {why}. Check with Noah, run "
                      f"`done \"{it.get('title')}\"` if it did upload, then run run-all again.")
                return 2
            print(f"{it.get('title')}: uploaded ({said[:60]}), marked uploaded")
        elif r["stage"] in ("filled", "confirm_open"):
            print(f"STOPPED: {it.get('title')} is waiting for Noah, but I don't know which window to watch.")
            return 2
    print("all done")
    return 0


def take_shot(conf, url, key, window, max_width, png_format):
    """Screenshot a Studio window into SHOTS; returns the path and a line about it."""
    wid = pick_window(conf, url, key, window)
    q = f"/screenshot?window={wid}" + (f"&max_width={max_width}" if max_width else "") + ("&format=png" if png_format else "")
    _, headers, png = call(url, key, "GET", q)
    os.makedirs(SHOTS, exist_ok=True)
    ext = "png" if png[:4] == b"\x89PNG" else "jpg"
    path = os.path.join(SHOTS, f"studio-{wid}-{int(time.time() * 1000)}.{ext}")
    with open(path, "wb") as f:
        f.write(png)
    conf["window"] = wid
    save_conf(conf)
    h = {k.lower(): v for k, v in headers.items()}
    title = json.loads(h.get("x-window-title", '""'))
    return path + "\n" + f"window {wid} \"{title}\" - click coordinates are pixels in this image (scale {h.get('x-scale')})"


def main_window_shot(conf, url, key, a):
    """Screenshot Studio's main window (the 3D view), not the last window used."""
    wid = a.window
    if wid is None:
        wins = get_json(url, key, "/windows")["windows"]
        main = [w for w in wins if "roblox studio" in (w.get("title") or "").lower()] or wins
        if not main:
            print("NOT NOW: Roblox Studio isn't open on Noah's PC.")
            return 2
        wid = max(main, key=lambda w: (w["rect"][2] - w["rect"][0]) * (w["rect"][3] - w["rect"][1]))["id"]
    print(take_shot(conf, url, key, wid, a.max_width, False))
    return 0


def pick_window(conf, url, key, given):
    if given is not None:
        return given
    if conf.get("window") is not None:
        return conf["window"]
    wins = get_json(url, key, "/windows")["windows"]
    if not wins:
        raise SystemExit("Roblox Studio isn't open on Noah's PC (no Studio windows).")
    front = [w for w in wins if w.get("foreground")]
    if front:
        return front[0]["id"]
    return max(wins, key=lambda w: (w["rect"][2] - w["rect"][0]) * (w["rect"][3] - w["rect"][1]))["id"]


def save_shot(conf, r):
    """Save the screenshot a batch / fill-item / wait answer carries; print its path."""
    shot_r = r.get("screenshot")
    if shot_r:
        os.makedirs(SHOTS, exist_ok=True)
        b64 = shot_r.get("jpeg_base64") or shot_r.get("png_base64")
        ext = "jpg" if shot_r.get("jpeg_base64") else "png"
        path = os.path.join(SHOTS, f"studio-{shot_r['window']}-{int(time.time() * 1000)}.{ext}")
        with open(path, "wb") as f:
            f.write(base64.b64decode(b64))
        conf["window"] = shot_r["window"]
        save_conf(conf)
        print(path)
        print(f"window {shot_r['window']} \"{shot_r['title']}\" (scale {shot_r['scale']:.4f})")
    elif r.get("screenshot_error"):
        print("no screenshot: " + r["screenshot_error"])


def main(argv=None):
    ap = argparse.ArgumentParser(prog="studioctl", description="Control Roblox Studio on Noah's PC (safely).")
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("setup")
    p.add_argument("url")
    p.add_argument("key")
    sub.add_parser("status")
    sub.add_parser("windows")
    p = sub.add_parser("shot")
    p.add_argument("--window", type=int)
    p.add_argument("--max-width", type=int)
    p.add_argument("--png", action="store_true", help="PNG instead of JPEG (bigger)")
    sub.add_parser("items")
    p = sub.add_parser("fill-item")
    p.add_argument("title")
    p.add_argument("--submit", action="store_true", help="Full Access only: click the fee button and Pay & Submit")
    p.add_argument("--stop-at-confirm", action="store_true",
                   help="with --submit: click the fee button, then stop at Roblox's 'Pay & Submit' question for Noah")
    p.add_argument("--shot", action="store_true", help="also take one screenshot at the end")
    p = sub.add_parser("pick")
    g = p.add_mutually_exclusive_group(required=True)
    g.add_argument("--mesh", metavar="PATH", help="one .obj/.fbx file (full path)")
    g.add_argument("--textures", metavar="FOLDER", help="a folder of .png/.jpg files")
    p.add_argument("--files", help="with --textures: comma-separated file names (default: every PNG/JPG there)")
    p = sub.add_parser("batch-hair")
    p.add_argument("--style", required=True)
    p.add_argument("--type", required=True, help="hair type, e.g. Wolfcut, ShortMessy, LongWavy, Pigtails, Bun")
    p.add_argument("--mesh", metavar="PATH", help="load this .obj/.fbx first")
    p.add_argument("--textures", metavar="FOLDER", help="load the textures in this folder first")
    p.add_argument("--files", help="with --textures: comma-separated file names")
    p.add_argument("--no-pause-fit", action="store_true", help="don't wait for Noah to check the fit")
    p.add_argument("--pause-thumb", action="store_true", help="wait for Noah to check the thumbnail")
    p.add_argument("--wait", type=float, default=3600, help="seconds to wait at a pause (default 3600)")
    p.add_argument("--then", choices=["stop", "fill", "stop-at-confirm", "submit"], default="stop",
                   help="after the colors are made: stop (default), fill each upload form, or submit (Full Access only)")
    p.add_argument("--limit", type=int)
    p.add_argument("--restart", action="store_true", help="start over even if a run is already going or waiting")
    p = sub.add_parser("batch-status")
    p.add_argument("--follow", action="store_true", help="keep printing each stage until the run is done")
    p.add_argument("--wait", type=float, default=3600, help="with --follow: seconds to wait at a pause (default 3600)")
    sub.add_parser("continue")
    p = sub.add_parser("thumb-info")
    p.add_argument("title", help="item title or id")
    p = sub.add_parser("fit-view")
    p.add_argument("--angle", default="three_quarter", choices=["three_quarter", "front", "side", "back", "other_side"])
    p.add_argument("--shot", action="store_true", help="and take a screenshot")
    p.add_argument("--window", type=int)
    p.add_argument("--max-width", type=int)
    p = sub.add_parser("learn")
    p.add_argument("ids", nargs="*", help="catalog ids or catalog links")
    p.add_argument("--type", dest="hair_type", help="hair type, e.g. Wolfcut")
    g = p.add_mutually_exclusive_group()
    g.add_argument("--show", action="store_true", help="show what was learned")
    g.add_argument("--reset", action="store_true", help="forget what was learned")
    p.add_argument("--json", action="store_true", help="print the numbers as JSON")
    p = sub.add_parser("thumb")
    p.add_argument("title", help="item title or id")
    p.add_argument("--zoom", type=float, help="distance multiplier (0.8 = 20%% closer)")
    p.add_argument("--distance", type=float, help="studs from the middle of the hair")
    p.add_argument("--orbit", type=float, help="degrees around the hair (+ = counter-clockwise from above)")
    p.add_argument("--pitch", type=float, help="degrees up (+) or down (-)")
    p.add_argument("--reset", action="store_true", help="back to the automatic framing")
    p.add_argument("--shot", action="store_true", help="then show it in the 3D view and take a screenshot")
    p.add_argument("--window", type=int)
    p.add_argument("--max-width", type=int)
    p = sub.add_parser("thumb-view")
    p.add_argument("title", help="item title or id")
    p.add_argument("--shot", action="store_true", help="and take a screenshot")
    p.add_argument("--window", type=int)
    p.add_argument("--max-width", type=int)
    p = sub.add_parser("discard")
    p.add_argument("--window", type=int, help="the upload window (fill-item's \"dialog\")")
    p = sub.add_parser("selftest")
    p.add_argument("title", nargs="?", help="item to test with (default: the first Ready item)")
    p = sub.add_parser("run-all")
    p.add_argument("--submit", action="store_true", help="Full Access only, within its budget: also pay and submit each one")
    p.add_argument("--stop-at-confirm", action="store_true", help="with --submit: stop at each 'Pay & Submit' question for Noah")
    p.add_argument("--limit", type=int, help="do at most this many items")
    p.add_argument("--wait-each", type=float, default=900,
                   help="without --submit: seconds to wait for Noah to submit each one (default 900)")
    p = sub.add_parser("wait")
    p.add_argument("--window", type=int)
    p.add_argument("--text", action="append", default=[])
    p.add_argument("--ocr", action="append", default=[], help="wait until this text is READ off the screen "
                   "(for words Studio draws itself, e.g. \"Validation Succeeded\")")
    p.add_argument("--no-change", action="store_true", help="don't stop just because the window changed")
    p.add_argument("--timeout", type=float, default=30)
    p.add_argument("--shot", action="store_true")
    p = sub.add_parser("click")
    p.add_argument("x", type=float, nargs="?")
    p.add_argument("y", type=float, nargs="?")
    p.add_argument("--window", type=int)
    p.add_argument("--right", action="store_true")
    p.add_argument("--double", action="store_true")
    p.add_argument("--at-ocr", metavar="TEXT", help="read the window and click this text (no shot or x/y needed)")
    p.add_argument("--nth", type=int, help="with --at-ocr: which match, if the text is on screen more than once (1 = top)")
    p = sub.add_parser("scroll")
    p.add_argument("x", type=float)
    p.add_argument("y", type=float)
    p.add_argument("clicks", type=int)
    p.add_argument("--window", type=int)
    p = sub.add_parser("type")
    p.add_argument("text", nargs="?")
    p.add_argument("--file")
    p.add_argument("--window", type=int)
    p = sub.add_parser("key")
    p.add_argument("key")
    p.add_argument("--window", type=int)
    p = sub.add_parser("focus")
    p.add_argument("--window", type=int)
    p = sub.add_parser("select")
    p.add_argument("label")
    p.add_argument("option")
    p.add_argument("--window", type=int)
    p.add_argument("--at", type=float, nargs=2, metavar=("X", "Y"))
    p = sub.add_parser("text")
    p.add_argument("--window", type=int)
    p.add_argument("--all", action="store_true", help="also show unnamed controls")
    p.add_argument("--json", action="store_true")
    p = sub.add_parser("batch")
    p.add_argument("file")
    p.add_argument("--shot-window", type=int)
    p.add_argument("--max-width", type=int)
    sub.add_parser("list")
    p = sub.add_parser("done")
    p.add_argument("title")
    a = ap.parse_args(argv)

    if a.cmd == "setup":
        save_conf({"url": a.url.rstrip("/"), "key": a.key})
        conf, url, key = load_conf()
        st = get_json(url, key, "/status")
        print(f"Connected. Mode: {st.get('mode', 'normal').upper()}. Studio windows: {len(st['windows'])}. Paused: {st['paused']}.")
        print("Rules:", st["rules"])
        return 0

    conf, url, key = load_conf()
    try:
        if a.cmd == "status":
            print(json.dumps(get_json(url, key, "/status"), indent=2))
        elif a.cmd == "windows":
            for w in get_json(url, key, "/windows")["windows"]:
                r = w["rect"]
                print(f"{w['id']}\t{r[2] - r[0]}x{r[3] - r[1]}\t{'FRONT' if w['foreground'] else '     '}\t{w['title']}")
        elif a.cmd == "shot":
            print(take_shot(conf, url, key, a.window, a.max_width, a.png))
        elif a.cmd == "click" and a.at_ocr:
            body = {"text": a.at_ocr, "button": "right" if a.right else "left", "double": a.double, "nth": a.nth}
            wid = a.window if a.window is not None else conf.get("window")
            if wid is not None:
                body["window"] = wid
            r = post(url, key, "/click-text", body)
            conf["window"] = r.get("window", wid)
            save_conf(conf)
            print(f"clicked \"{r['read']}\" at {r['at'][0]},{r['at'][1]} in window {r['window']}.")
        elif a.cmd == "click":
            if a.x is None or a.y is None:
                raise SystemExit("click needs X Y (from your latest shot), or --at-ocr \"text\".")
            wid = pick_window(conf, url, key, a.window)
            r = post(url, key, "/click", {"window": wid, "x": a.x, "y": a.y, "button": "right" if a.right else "left", "double": a.double})
            print("clicked" + (f" \"{r['clicked']}\"" if r.get("clicked") else "") + ". Take a new shot to see the result.")
        elif a.cmd == "scroll":
            wid = pick_window(conf, url, key, a.window)
            post(url, key, "/scroll", {"window": wid, "x": a.x, "y": a.y, "clicks": a.clicks})
            print("scrolled")
        elif a.cmd == "type":
            text = a.text
            if a.file:
                with open(a.file, "r", encoding="utf-8") as f:
                    text = f.read()
            if text is None:
                text = sys.stdin.read()
            post(url, key, "/type", {"text": text, **({"window": a.window} if a.window is not None else {})})
            print("typed")
        elif a.cmd == "key":
            post(url, key, "/key", {"key": a.key, **({"window": a.window} if a.window is not None else {})})
            print("pressed " + a.key)
        elif a.cmd == "focus":
            wid = pick_window(conf, url, key, a.window)
            r = post(url, key, "/focus", {"window": wid})
            print("Studio is in front" if r["ok"] else "Couldn't bring Studio to the front - ask Noah to click on Studio.")
        elif a.cmd == "select":
            wid = pick_window(conf, url, key, a.window)
            body = {"window": wid, "label": a.label, "option": a.option}
            if a.at:
                body["at"] = list(a.at)
            r = post(url, key, "/select", body)
            print(f"selected \"{r['chosen']}\" ({r['method']})")
        elif a.cmd == "text":
            wid = pick_window(conf, url, key, a.window)
            r = get_json(url, key, f"/text?window={wid}")
            if a.json:
                print(json.dumps(r, indent=2, ensure_ascii=False))
            else:
                print(f"window {r['window']} \"{r['title']}\" - {r['note']}")
                for e in r["elements"]:
                    if not a.all and not (e.get("name") or e.get("value")):
                        continue
                    pos = f"@{e['x']},{e['y']}" if "x" in e else ""
                    val = f" = {e['value']!r}" if e.get("value") else ""
                    print(f"{e['type'] or '?':<12} {pos:<12} {e.get('name', '')!r}{val}")
        elif a.cmd == "batch":
            if a.file == "-":
                raw = sys.stdin.read()
            else:
                with open(a.file, "r", encoding="utf-8") as f:
                    raw = f.read()
            data = json.loads(raw)
            steps = data if isinstance(data, list) else data.get("steps")
            shot = {} if isinstance(data, list) else dict(data.get("shot") or {})
            if a.shot_window is not None:
                shot["window"] = a.shot_window
            if a.max_width:
                shot["max_width"] = a.max_width
            if "window" not in shot and conf.get("window") is not None:
                shot["window"] = conf["window"]
            for st in steps or []:
                if st.get("action") in ("click", "scroll", "select") and "window" not in st and conf.get("window") is not None:
                    st["window"] = conf["window"]
            r = post(url, key, "/batch", {"steps": steps, "shot": shot}, timeout=LONG_TIMEOUT)
            for res in r["results"]:
                extra = res.get("refused") or res.get("error") or (f"\"{res['clicked']}\"" if res.get("clicked") else "") or res.get("chosen") or ""
                print(f"step {res['step']:>2} {res['action']:<7} {'ok' if res.get('ok') else 'STOPPED'} {extra}")
            save_shot(conf, r)
            if not r["ok"]:
                return 2
        elif a.cmd == "items":
            r = get_json(url, key, "/items")
            print(f"source: {r['source']}" + (f" - selected: {r['selected']}" if r.get("selected") else ""))
            for it in r["items"]:
                status = it.get("status") or ("done" if it.get("done") else "?")
                if it.get("uploaded") or it.get("done"):
                    status = "UPLOADED"
                print(f"- {it.get('title')} [{status}]" + (f"  id={it['id']}" if it.get("id") else ""))
                if it.get("description"):
                    print("    description: " + it["description"].replace("\n", " / ")[:300])
                for p in it.get("problems") or []:
                    print(f"    ! {p}")
        elif a.cmd == "fill-item":
            r = post(url, key, "/fill-item", {"title": a.title, "submit": a.submit, "stop_at_confirm": a.stop_at_confirm},
                     timeout=LONG_TIMEOUT)
            print(("OK " if r["ok"] else "STOPPED ") + f"({r['stage']}" + (f", {r['detail']}" if r.get("detail") else "") + f"): {r['message']}"
                  + (f"  [{r['seconds']} s]" if r.get("seconds") is not None else ""))
            if not r["ok"]:
                times = r.get("step_times") or []
                for i, st in enumerate(r.get("steps") or []):
                    print("  step" + (f" {times[i]:>6.1f}s" if i < len(times) else "") + ": " + st)
                for w in r.get("windows") or []:
                    print("  studio window: " + w)
            for p in r.get("problems") or []:
                print("  problem: " + p)
            for t in r.get("texts") or []:
                print("  studio says: " + t)
            if r.get("ocr"):
                print("  on screen (x, y in the window):")
                for o in r["ocr"]:
                    print(f"    {o['x']:>5},{o['y']:<5} {o['text']}")
            for t in r.get("seen") or []:
                print("  in the list: " + t)
            if a.shot:
                wid = r.get("window") or conf.get("window")
                if wid:
                    _, _, img = call(url, key, "GET", f"/screenshot?window={wid}&format=jpeg")
                    save_shot(conf, {"screenshot": {"window": wid, "title": "", "scale": 0.0,
                                                    "jpeg_base64": base64.b64encode(img).decode()}})
            if not r["ok"]:
                return 2
        elif a.cmd == "pick":
            r = pick(url, key, a.mesh, a.textures, a.files)
            print(json.dumps(r, ensure_ascii=False))
            if not r.get("ok"):
                return 2
        elif a.cmd == "batch-hair":
            return batch_hair(conf, url, key, a)
        elif a.cmd == "batch-status":
            if a.follow:
                return follow_batch(url, key, time.time(), a.wait)
            print(json.dumps(_batch_status(url, key), ensure_ascii=False))
        elif a.cmd == "continue":
            r = post(url, key, "/easy", {"op": "continue"})
            print(("OK: " if r["ok"] else "NOT NOW: ") + str(r["message"]))
            if not r["ok"]:
                return 2
        elif a.cmd in ("thumb", "thumb-view"):
            body = {"title": a.title, "view_only": a.cmd == "thumb-view"}
            if a.cmd == "thumb":
                body.update({k: v for k, v in (("zoom", a.zoom), ("distance", a.distance), ("orbit", a.orbit),
                                                 ("pitch", a.pitch)) if v is not None})
                if a.reset:
                    body["reset"] = True
            r = post(url, key, "/thumb", body)
            print(("OK: " if r["ok"] else "NOT NOW: ") + str(r["message"]))
            if not r["ok"]:
                return 2
            if a.shot:
                if a.cmd == "thumb":
                    post(url, key, "/thumb", {"title": a.title, "view_only": True})
                time.sleep(1.2)  # the plugin sets the 3D view again after a moment
                return main_window_shot(conf, url, key, a)
        elif a.cmd == "fit-view":
            r = post(url, key, "/fit-view", {"angle": a.angle})
            print(("OK: " if r["ok"] else "NOT NOW: ") + str(r["message"]))
            if not r["ok"]:
                return 2
            if a.shot:
                time.sleep(0.5)
                return main_window_shot(conf, url, key, a)
        elif a.cmd == "learn":
            return learn(url, key, a)
        elif a.cmd == "thumb-info":
            r = post(url, key, "/thumb-info", {"title": a.title})
            print(r["message"])
            if not r["ok"]:
                return 2
        elif a.cmd == "discard":
            body = {} if a.window is None else {"window": a.window}
            r = post(url, key, "/discard", body)
            print("discarded: the upload window is closed" + (" (clicked Discard)" if r.get("clicked") else ""))
        elif a.cmd == "run-all":
            return run_all(conf, url, key, a)
        elif a.cmd == "selftest":
            return selftest(conf, url, key, a)
        elif a.cmd == "wait":
            body = {"texts": a.text, "ocr": a.ocr, "change": not a.no_change and not a.ocr, "timeout": a.timeout, "shot": a.shot}
            wid = a.window if a.window is not None else conf.get("window")
            if wid is not None:
                body["window"] = wid
            r = post(url, key, "/wait", body, timeout=LONG_TIMEOUT)
            print(f"{r['reason']} after {r['waited_s']:.1f}s" + (f": {r['matched']}" if r.get("matched") else ""))
            save_shot(conf, r)
        elif a.cmd == "list":
            print(json.dumps(get_json(url, key, "/list"), indent=2, ensure_ascii=False))
        elif a.cmd == "done":
            r = post(url, key, "/done", {"title": a.title})
            print(f"marked done ({r['done']} done in total)")
    except Refused as e:
        print(str(e))
        return 2
    except Failed as e:
        print(str(e))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
