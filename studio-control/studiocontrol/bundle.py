"""Where things live, for both the one-file exe and running from the source folder.

  data_dir()       settings, key, logs. In the exe: %LOCALAPPDATA%\\SecretCoStudioControl, so a newer
                   exe (wherever it's saved) keeps the same key and settings. From source: this folder.
  resource(path)   files packed inside the exe (studioctl.py, the plugin, the Grok Bot prompt)
  install_plugin() copies the packed Studio plugin into Roblox's local Plugins folder
  grok_prompt()    the Grok Bot prompt with this PC's address and key filled in
  setup_claude_code()  makes the folder Claude Code runs in: studioctl.exe + its settings + CLAUDE.md
"""

import hashlib
import os
import shutil
import sys

from .version import REPO, VERSION

APP_NAME = "SecretCoStudioControl"
PLUGIN_FILE = "SecretCoUGCSetup.rbxmx"
SOURCE_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def frozen():
    return bool(getattr(sys, "frozen", False))


def data_dir(env=None):
    env = os.environ if env is None else env
    if not frozen():
        return SOURCE_ROOT
    base = env.get("LOCALAPPDATA") or os.path.expanduser("~")
    d = os.path.join(base, APP_NAME)
    os.makedirs(d, exist_ok=True)
    return d


def resource(rel):
    """A file shipped with the program (inside the exe, or in the source tree)."""
    if frozen():
        return os.path.join(getattr(sys, "_MEIPASS", SOURCE_ROOT), rel)
    candidates = {
        "client/studioctl.py": [os.path.join(SOURCE_ROOT, "client", "studioctl.py")],
        "GROK_BOT_PROMPT.md": [os.path.join(SOURCE_ROOT, "GROK_BOT_PROMPT.md")],
        "CLAUDE_CODE.md": [os.path.join(SOURCE_ROOT, "CLAUDE_CODE.md")],
        "tools/studioctl.exe": [os.path.join(SOURCE_ROOT, "dist", "studioctl.exe")],
        "plugin/" + PLUGIN_FILE: [os.path.join(os.path.dirname(SOURCE_ROOT), "build", PLUGIN_FILE)],
    }
    for p in candidates.get(rel, [os.path.join(SOURCE_ROOT, rel)]):
        if os.path.exists(p):
            return p
    return candidates.get(rel, [os.path.join(SOURCE_ROOT, rel)])[0]


def sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def plugins_dir(env=None):
    env = os.environ if env is None else env
    base = env.get("LOCALAPPDATA")
    return os.path.join(base, "Roblox", "Plugins") if base else None


def install_plugin(env=None, src=None):
    """Put the packed plugin in Studio's Plugins folder if it's missing or older.

    Returns (status, message). status: "installed", "updated", "current", "no_plugin", "no_folder".
    Never deletes anything: other copies of the plugin are only reported.
    """
    src = src or resource("plugin/" + PLUGIN_FILE)
    if not os.path.exists(src):
        return "no_plugin", "This copy has no plugin packed in (running from source? use build/" + PLUGIN_FILE + ")."
    folder = plugins_dir(env)
    if not folder:
        return "no_folder", "Couldn't find Roblox's Plugins folder (LOCALAPPDATA isn't set)."
    os.makedirs(folder, exist_ok=True)
    dst = os.path.join(folder, PLUGIN_FILE)
    others = sorted(n for n in os.listdir(folder)
                    if n.lower().startswith("secretcougcsetup") and n != PLUGIN_FILE)
    extra = ""
    if others:
        extra = (" Other copies of the plugin are in the Plugins folder too (" + ", ".join(others)
                 + "); delete them so Studio doesn't load it twice.")
    if os.path.exists(dst) and sha(dst) == sha(src):
        return "current", "Studio plugin is up to date." + extra
    status = "updated" if os.path.exists(dst) else "installed"
    tmp = dst + ".new"
    shutil.copyfile(src, tmp)
    os.replace(tmp, dst)
    verb = "Updated" if status == "updated" else "Installed"
    return status, f"{verb} the Studio plugin ({dst}). Studio loads it straight away, or after you reopen Studio." + extra


def grok_prompt(address, key, path=None):
    path = path or resource("GROK_BOT_PROMPT.md")
    with open(path, "r", encoding="utf-8") as f:
        text = f.read()
    if "\n---\n" in text:
        text = text.split("\n---\n", 1)[1]
    import re
    text = re.sub(r"(?<![A-Za-z_])ADDRESS(?![A-Za-z_])", lambda m: address, text)
    text = re.sub(r"(?<![A-Za-z_])KEY(?![A-Za-z_])", lambda m: key, text)
    return text.strip() + "\n"


CLAUDE_FOLDER_NAME = "SecretCo AI"

# Claude Code's project settings for that folder: it may run studioctl.exe without asking each
# time; it must not touch Studio Control's own settings (key, safety settings) or reach the server
# around studioctl. Noah's own tweaks go in .claude/settings.local.json, which this never touches.
CLAUDE_SETTINGS = {
    "permissions": {
        "allow": [
            "Bash(./studioctl.exe *)",
            "Bash(./studioctl.exe)",
            "Read(./shots/**)",
        ],
        "deny": [
            "Read(~/AppData/Local/SecretCoStudioControl/**)",
            "Edit(~/AppData/Local/SecretCoStudioControl/**)",
            "Edit(./studioctl.json)",
            "Edit(./studioctl.exe)",
            "Edit(./.claude/**)",
            "Bash(curl *)",
            "Bash(Invoke-WebRequest *)",
            "Bash(iwr *)",
            "WebFetch",
        ],
    },
}


def claude_folder(env=None):
    env = os.environ if env is None else env
    home = env.get("USERPROFILE") or os.path.expanduser("~")
    return os.path.join(home, CLAUDE_FOLDER_NAME)


def _write_if_changed(path, data):
    if os.path.exists(path):
        with open(path, "rb") as f:
            if f.read() == data:
                return False
    tmp = path + ".new"
    with open(tmp, "wb") as f:
        f.write(data)
    os.replace(tmp, path)
    return True


def setup_claude_code(url, key, folder=None, exe_src=None, guide_src=None):
    """Make (or refresh) the folder Claude Code is opened in. Returns (folder, [notes]).

    Writes studioctl.exe, studioctl.json (local address + key), CLAUDE.md, .claude/settings.json
    and shots/. Never deletes anything; only replaces the files it made.
    """
    import json

    folder = folder or claude_folder()
    os.makedirs(os.path.join(folder, "shots"), exist_ok=True)
    os.makedirs(os.path.join(folder, ".claude"), exist_ok=True)
    notes = []
    exe_src = exe_src or resource("tools/studioctl.exe")
    exe_dst = os.path.join(folder, "studioctl.exe")
    if os.path.exists(exe_src):
        if not os.path.exists(exe_dst) or sha(exe_dst) != sha(exe_src):
            try:
                tmp = exe_dst + ".new"
                shutil.copyfile(exe_src, tmp)
                os.replace(tmp, exe_dst)
                notes.append("studioctl.exe updated")
            except OSError as e:  # e.g. Claude Code is running it right now
                notes.append(f"couldn't update studioctl.exe ({e}); close Claude Code and try again")
    else:
        notes.append("this copy has no studioctl.exe packed in (running from source: use client/studioctl.py)")
    conf = json.dumps({"url": url.rstrip("/"), "key": key}, indent=2).encode()
    if _write_if_changed(os.path.join(folder, "studioctl.json"), conf):
        notes.append("address/key saved")
    with open(guide_src or resource("CLAUDE_CODE.md"), "rb") as f:
        guide = f.read()
    if _write_if_changed(os.path.join(folder, "CLAUDE.md"), guide):
        notes.append("CLAUDE.md updated")
    settings = (json.dumps(CLAUDE_SETTINGS, indent=2) + "\n").encode()
    if _write_if_changed(os.path.join(folder, ".claude", "settings.json"), settings):
        notes.append("Claude Code permissions updated")
    return folder, notes


def releases_url():
    return f"https://github.com/{REPO}/releases/latest" if REPO else None


def client_sha():
    p = resource("client/studioctl.py")
    return sha(p) if os.path.exists(p) else ""


__all__ = ["VERSION", "setup_claude_code", "claude_folder", "data_dir", "resource", "install_plugin", "grok_prompt", "releases_url", "client_sha", "frozen"]
