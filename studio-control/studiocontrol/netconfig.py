"""Settings file, secret key, and which network address to listen on."""

import ipaddress
import json
import os
import secrets
import shutil
import socket
import subprocess

DEFAULTS = {
    "host": "tailscale",  # "tailscale" = only the private Tailscale address; or an IP like "127.0.0.1"
    "port": 8765,
    "key": "",
    "hotkeys": {"kill": "ctrl+alt+x", "pause": "ctrl+alt+p", "zone": "ctrl+alt+b"},
    "min_seconds_between_actions": 0.15,
    "max_actions_per_minute": 180,
    "blocked_click_words": None,  # None = the built-in list (policy.py)
    "lock_words": None,
    "blocked_exact_names": None,
    # Full Access keeps these blocked unless you change true -> false here.
    "full_access_hard_blocks": {"prices_and_sales": True, "buy_robux_premium": True, "delete": True},
    # Counted against a Full Access Robux budget when the fee can't be read from the window.
    "assumed_upload_fee_robux": 750,
    # Full Access dialog: is "whole computer" ticked when it opens?
    "full_access_whole_computer_default": True,
    # Screenshots for Grok Bot: JPEG at 1000 px wide is plenty to read the form and much cheaper.
    "screenshot_format": "jpeg",
    "screenshot_max_width": 1000,
    # The plugin's AI helper mode talks to Studio Control here (this PC only).
    "bridge_port": 8766,
    # Noah's live view link uses this view-only key (made automatically).
    "view_key": "",
    # fill-item's field labels / button names, if Studio's window uses other words (see fillitem.py).
    "fill_recipe": None,
}

TAILSCALE_NET = ipaddress.ip_network("100.64.0.0/10")


def load(path):
    s = json.loads(json.dumps(DEFAULTS))
    if os.path.exists(path):
        with open(path, "r", encoding="utf-8") as f:
            user = json.load(f)
        for k, v in user.items():
            if isinstance(v, dict) and isinstance(s.get(k), dict):
                s[k].update(v)
            else:
                s[k] = v
    if not s.get("key") or len(s["key"]) < 24:
        s["key"] = secrets.token_urlsafe(32)
    if not s.get("view_key") or len(s["view_key"]) < 16 or s["view_key"] == s["key"]:
        s["view_key"] = secrets.token_urlsafe(18)
    save(path, s)
    return s


def save(path, s):
    with open(path, "w", encoding="utf-8") as f:
        json.dump(s, f, indent=2)


def new_key(path, s):
    s["key"] = secrets.token_urlsafe(32)
    save(path, s)
    return s["key"]


def is_tailscale(ip):
    try:
        return ipaddress.ip_address(ip) in TAILSCALE_NET
    except ValueError:
        return False


def tailscale_ip(addresses=None, run=subprocess.run):
    """This PC's Tailscale IPv4 address, or None."""
    exe = shutil.which("tailscale") or r"C:\Program Files\Tailscale\tailscale.exe"
    try:
        kw = {"creationflags": 0x08000000} if os.name == "nt" else {}  # CREATE_NO_WINDOW: no console flash
        out = run([exe, "ip", "-4"], capture_output=True, text=True, timeout=5, **kw)
        for line in (out.stdout or "").split():
            if is_tailscale(line.strip()):
                return line.strip()
    except (OSError, subprocess.SubprocessError):
        pass
    if addresses is None:
        try:
            addresses = socket.gethostbyname_ex(socket.gethostname())[2]
        except OSError:
            addresses = []
    for a in addresses:
        if is_tailscale(a):
            return a
    return None


def listen_hosts(s, **kw):
    """Where to listen: always 127.0.0.1 (Claude Code / an AI on this PC), plus the Tailscale address
    when Tailscale is running (an AI on another computer). Returns (hosts, note)."""
    hosts = ["127.0.0.1"]
    h = s.get("host") or "tailscale"
    if h in ("local", "localhost", "127.0.0.1"):
        return hosts, "This PC only (host is \"local\")."
    other, err = resolve_host(s, **kw)
    if other and other not in hosts:
        hosts.append(other)
        return hosts, None
    if err and h != "tailscale":
        return hosts, err
    return hosts, "Tailscale isn't running, so only an AI on THIS PC (Claude Code) can connect."


def resolve_host(s, **kw):
    """(host, error). Refuses to listen on the open internet / home Wi-Fi by default."""
    h = s.get("host") or "tailscale"
    if h == "tailscale":
        ip = tailscale_ip(**kw)
        if not ip:
            return None, "Tailscale isn't running on this PC (no 100.x.x.x address). Install it from tailscale.com, sign in, then start me again."
        return ip, None
    if h in ("local", "localhost"):
        return "127.0.0.1", None
    if h in ("0.0.0.0", "::", ""):
        return None, "Listening on every network is not allowed. Use \"tailscale\" or \"127.0.0.1\"."
    return h, None
