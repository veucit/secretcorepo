"""helper_settings.json: hotkeys, timeouts and how to recognise the Save to Roblox window.
Created with these defaults the first time the helper runs; edit it with Notepad if needed."""

import json
import os

DEFAULTS = {
    "hotkeys": {
        "fill": "ctrl+alt+f",
        "next": "ctrl+alt+n",
        "capture": "ctrl+alt+c",
        "kill": "ctrl+alt+x",
    },
    # Regular expressions for the Save to Roblox window's title (case-insensitive).
    "window_title_patterns": ["^Save to Roblox", "Asset Configuration", "Avatar Item", "^Upload", "^Publish"],
    "studio_processes": ["RobloxStudioBeta.exe"],
    "dialog_timeout_s": 10,
    "next_dialog_timeout_s": 120,
    "after_submit_timeout_s": 15,
    "dropdown_wait_s": 0.6,
    "step_wait_s": 0.25,
    "image_match_confidence": 0.9,
}


def load(path):
    settings = json.loads(json.dumps(DEFAULTS))
    if os.path.exists(path):
        try:
            with open(path, "r", encoding="utf-8") as f:
                user = json.load(f)
            for k, v in user.items():
                if isinstance(v, dict) and isinstance(settings.get(k), dict):
                    settings[k].update(v)
                else:
                    settings[k] = v
        except (ValueError, OSError):
            pass
    else:
        with open(path, "w", encoding="utf-8") as f:
            json.dump(DEFAULTS, f, indent=1)
    # The kill switch can't be switched off.
    if not settings["hotkeys"].get("kill"):
        settings["hotkeys"]["kill"] = DEFAULTS["hotkeys"]["kill"]
    return settings
