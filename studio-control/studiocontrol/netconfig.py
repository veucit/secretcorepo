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
        out = run([exe, "ip", "-4"], capture_output=True, text=True, timeout=5)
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


def resolve_host(s, **kw):
    """(host, error). Refuses to listen on the open internet / home Wi-Fi by default."""
    h = s.get("host") or "tailscale"
    if h == "tailscale":
        ip = tailscale_ip(**kw)
        if not ip:
            return None, "Tailscale isn't running on this PC (no 100.x.x.x address). Install it from tailscale.com, sign in, then start me again."
        return ip, None
    if h in ("0.0.0.0", "::", ""):
        return None, "Listening on every network is not allowed. Use \"tailscale\" or \"127.0.0.1\"."
    return h, None
