"""Where things live, for both the one-file exe and running from the source folder.

  data_dir()       settings, key, logs. In the exe: %LOCALAPPDATA%\\SecretCoStudioControl, so a newer
                   exe (wherever it's saved) keeps the same key and settings. From source: this folder.
  resource(path)   files packed inside the exe (studioctl.py, the plugin, the Grok Bot prompt)
  install_plugin() copies the packed Studio plugin into Roblox's local Plugins folder
  grok_prompt()    the Grok Bot prompt with this PC's address and key filled in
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
    return text.replace("ADDRESS", address).replace("KEY", key).strip() + "\n"


def releases_url():
    return f"https://github.com/{REPO}/releases/latest" if REPO else None


def client_sha():
    p = resource("client/studioctl.py")
    return sha(p) if os.path.exists(p) else ""


__all__ = ["VERSION", "data_dir", "resource", "install_plugin", "grok_prompt", "releases_url", "client_sha", "frozen"]
