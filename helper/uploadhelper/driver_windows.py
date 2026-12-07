"""Does the actual screen work on Windows: finds Studio's Save to Roblox window, clicks the
calibrated spots and moves text through the clipboard.

Finding things, in order of preference:
  1. Windows accessibility (UI Automation via pywinauto): Studio's top-level windows, their
     titles, the text inside them, and - if Studio exposes them - the actual controls.
  2. A screenshot of the window's top-left area taken during calibration (pyautogui image
     search), when Windows can't see the window.
Every click lands on a calibrated spot inside the window (runner.py checks that).
"""

import ctypes
import re
import time

try:  # match pyautogui's pixels to Windows' on scaled (125% / 150%) displays
    ctypes.windll.shcore.SetProcessDpiAwareness(2)
except Exception:  # noqa: BLE001
    try:
        ctypes.windll.user32.SetProcessDPIAware()
    except Exception:  # noqa: BLE001
        pass

import keyboard
import psutil
import pyautogui
import pyperclip
import win32gui
import win32process
from pywinauto import Desktop

from .runner import Dialog

try:
    import cv2  # noqa: F401  (lets image search tolerate small differences)

    HAVE_CV = True
except ImportError:
    HAVE_CV = False

pyautogui.FAILSAFE = True  # slam the mouse into a screen corner = emergency stop
pyautogui.PAUSE = 0.05


class WindowsDriver:
    def __init__(self, settings, anchor_path):
        self.settings = settings
        self.anchor_path = anchor_path
        self.desk = Desktop(backend="uia")
        self.patterns = [re.compile(p, re.I) for p in settings["window_title_patterns"]]
        self.process_names = {p.lower() for p in settings["studio_processes"]}
        self._saved_clipboard = None

    # Studio windows ------------------------------------------------------------------------
    def studio_pids(self):
        pids = set()
        for p in psutil.process_iter(["name"]):
            if (p.info.get("name") or "").lower() in self.process_names:
                pids.add(p.pid)
        return pids

    def _studio_windows(self):
        pids = self.studio_pids()
        out = []
        try:
            for w in self.desk.windows():
                try:
                    if w.process_id() in pids and w.is_visible():
                        out.append(w)
                        out.extend(c for c in w.children(control_type="Window") if c.is_visible())
                except Exception:  # noqa: BLE001
                    continue
        except Exception:  # noqa: BLE001
            pass
        return out

    def window_titles(self):
        titles = set()
        for w in self._studio_windows():
            try:
                t = w.window_text()
                if t:
                    titles.add(t)
            except Exception:  # noqa: BLE001
                pass
        return titles

    def _matches(self, title, cal):
        if not title:
            return False
        if cal and cal.window_title and title == cal.window_title:
            return True
        return any(p.search(title) for p in self.patterns)

    def find_dialog(self, cal):
        for w in self._studio_windows():
            try:
                title = w.window_text()
                if self._matches(title, cal):
                    r = w.rectangle()
                    if r.width() > 100 and r.height() > 100:
                        return Dialog(origin=(r.left, r.top), rect=(r.left, r.top, r.right, r.bottom), source="window", ref=w)
            except Exception:  # noqa: BLE001
                continue
        if cal and cal.anchor_image:
            try:
                kwargs = {"grayscale": True}
                if HAVE_CV:
                    kwargs["confidence"] = self.settings.get("image_match_confidence", 0.9)
                box = pyautogui.locateOnScreen(self.anchor_path, **kwargs)
            except Exception:  # noqa: BLE001  (ImageNotFoundException or missing file)
                box = None
            if box:
                w, h = cal.dialog_size
                left, top = int(box.left), int(box.top)
                return Dialog(origin=(left, top), rect=(left, top, left + w, top + h), source="image", ref=None)
        return None

    def studio_in_front(self):
        try:
            hwnd = win32gui.GetForegroundWindow()
            _, pid = win32process.GetWindowThreadProcessId(hwnd)
            return pid in self.studio_pids()
        except Exception:  # noqa: BLE001
            return False

    def dialog_texts(self, dialog):
        texts = set()
        if dialog and dialog.ref is not None:
            try:
                for e in dialog.ref.descendants(control_type="Text")[:300]:
                    t = e.window_text()
                    if t:
                        texts.add(t)
            except Exception:  # noqa: BLE001
                pass
        return texts

    def control_center(self, dialog, uia):
        if not dialog or dialog.ref is None or not uia:
            return None
        try:
            kwargs = {}
            if uia.get("control_type"):
                kwargs["control_type"] = uia["control_type"]
            for e in dialog.ref.descendants(**kwargs)[:500]:
                info = e.element_info
                if uia.get("automation_id") and info.automation_id == uia["automation_id"]:
                    p = e.rectangle().mid_point()
                    return (p.x, p.y)
                if not uia.get("automation_id") and uia.get("name") and info.name == uia["name"]:
                    p = e.rectangle().mid_point()
                    return (p.x, p.y)
        except Exception:  # noqa: BLE001
            return None
        return None

    # input -------------------------------------------------------------------------------------
    def click(self, x, y):
        pyautogui.click(x, y)

    def select_all(self):
        pyautogui.hotkey("ctrl", "a")

    def paste(self, text):
        pyperclip.copy(text)
        time.sleep(0.05)
        pyautogui.hotkey("ctrl", "v")

    def copy_selected(self):
        pyperclip.copy("")
        pyautogui.hotkey("ctrl", "c")
        time.sleep(0.15)
        return pyperclip.paste()

    def press_escape(self):
        pyautogui.press("esc")

    def wait_modifiers_released(self, timeout=3.0):
        """The hotkey's Ctrl/Alt may still be held - typing then would send Ctrl+Alt+A etc."""
        end = time.time() + timeout
        while time.time() < end:
            if not any(keyboard.is_pressed(k) for k in ("ctrl", "alt", "shift", "windows")):
                return
            time.sleep(0.05)

    def sleep(self, seconds):
        time.sleep(seconds)

    def save_clipboard(self):
        try:
            self._saved_clipboard = pyperclip.paste()
        except Exception:  # noqa: BLE001
            self._saved_clipboard = None

    def restore_clipboard(self):
        if self._saved_clipboard is not None:
            try:
                pyperclip.copy(self._saved_clipboard)
            except Exception:  # noqa: BLE001
                pass

    # calibration -------------------------------------------------------------------------------
    def mouse_position(self):
        p = pyautogui.position()
        return (p.x, p.y)

    def screen_size(self):
        s = pyautogui.size()
        return (s.width, s.height)

    def info_at(self, x, y):
        """(uia, window) for the control under the mouse, if Windows can see it."""
        uia, window = None, None
        try:
            e = self.desk.from_point(x, y)
            info = e.element_info
            uia = {"name": info.name, "control_type": info.control_type, "automation_id": info.automation_id}
            top = e.top_level_parent()
            if top.process_id() in self.studio_pids():
                r = top.rectangle()
                # Prefer the innermost Window-type element (a dialog inside Studio)
                cur = e
                while cur is not None and cur != top:
                    if cur.element_info.control_type == "Window" and self._matches(cur.window_text(), None):
                        r = cur.rectangle()
                        window = {"title": cur.window_text(), "rect": (r.left, r.top, r.right, r.bottom)}
                        break
                    cur = cur.parent()
                if window is None and self._matches(top.window_text(), None):
                    window = {"title": top.window_text(), "rect": (r.left, r.top, r.right, r.bottom)}
        except Exception:  # noqa: BLE001
            pass
        return uia, window

    def save_anchor(self, region):
        left, top, w, h = region
        pyautogui.screenshot(region=(left, top, w, h)).save(self.anchor_path)
