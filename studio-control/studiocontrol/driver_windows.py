"""Real screen work on Windows. Only ever looks at / acts on Roblox Studio's own windows."""

import ctypes
import io
import time

try:  # real pixels on 125% / 150% displays, so screenshots and clicks line up
    ctypes.windll.shcore.SetProcessDpiAwareness(2)
except Exception:  # noqa: BLE001
    try:
        ctypes.windll.user32.SetProcessDPIAware()
    except Exception:  # noqa: BLE001
        pass

import psutil
import pyautogui
import pyperclip
import win32con
import win32gui
import win32process
from PIL import ImageGrab
from pywinauto import Desktop
from pywinauto.controls.hwndwrapper import HwndWrapper

pyautogui.FAILSAFE = True  # slam the mouse into a screen corner = emergency stop
pyautogui.PAUSE = 0.05

GA_ROOT = 2
STUDIO_PROCESSES = {"robloxstudiobeta.exe", "robloxstudio.exe"}


class WindowsDriver:
    def __init__(self, process_names=None):
        self.process_names = {p.lower() for p in (process_names or STUDIO_PROCESSES)}
        self.desk = Desktop(backend="uia")
        self._pids = set()
        self._pids_at = 0.0

    # Studio ---------------------------------------------------------------------------------
    def _studio_pids(self):
        if time.time() - self._pids_at > 2:
            pids = set()
            for p in psutil.process_iter(["name"]):
                if (p.info.get("name") or "").lower() in self.process_names:
                    pids.add(p.pid)
            self._pids, self._pids_at = pids, time.time()
        return self._pids

    def _pid(self, hwnd):
        try:
            return win32process.GetWindowThreadProcessId(hwnd)[1]
        except Exception:  # noqa: BLE001
            return None

    def _is_studio(self, hwnd):
        return self._pid(hwnd) in self._studio_pids()

    def studio_windows(self):
        out = []
        fg = win32gui.GetForegroundWindow()
        fg_root = win32gui.GetAncestor(fg, GA_ROOT) if fg else 0
        pids = self._studio_pids()

        def visit(hwnd, _):
            if not win32gui.IsWindowVisible(hwnd) or self._pid(hwnd) not in pids:
                return True
            l, t, r, b = win32gui.GetWindowRect(hwnd)
            if r - l < 40 or b - t < 30 or win32gui.IsIconic(hwnd):
                return True
            out.append({"id": int(hwnd), "title": win32gui.GetWindowText(hwnd), "rect": [l, t, r, b], "foreground": hwnd == fg_root})
            return True

        win32gui.EnumWindows(visit, None)
        return out

    def root_at(self, x, y):
        try:
            h = win32gui.WindowFromPoint((int(x), int(y)))
            root = win32gui.GetAncestor(h, GA_ROOT) or h
            return {"id": int(root), "title": win32gui.GetWindowText(root), "rect": list(win32gui.GetWindowRect(root)), "studio": self._is_studio(root)}
        except Exception:  # noqa: BLE001
            return None

    def element_chain(self, x, y):
        """Names/types of the control under (x, y) and its parents, from Windows accessibility."""
        try:
            e = self.desk.from_point(int(x), int(y))
        except Exception:  # noqa: BLE001
            return None
        chain = []
        cur = e
        for _ in range(6):
            if cur is None:
                break
            try:
                info = cur.element_info
                chain.append((info.name or "", info.control_type or ""))
                if info.control_type == "Window":
                    break
                cur = cur.parent()
            except Exception:  # noqa: BLE001
                break
        return chain

    def studio_in_front(self):
        fg = win32gui.GetForegroundWindow()
        return bool(fg) and self._is_studio(win32gui.GetAncestor(fg, GA_ROOT) or fg)

    def focus(self, window_id):
        try:
            if win32gui.IsIconic(window_id):
                win32gui.ShowWindow(window_id, win32con.SW_RESTORE)
            HwndWrapper(window_id).set_focus()
            time.sleep(0.2)
            return self.studio_in_front()
        except Exception:  # noqa: BLE001
            return False

    def popup_texts(self):
        """Titles of all Studio windows, plus the text inside the smaller ones (pop-ups).
        The big main window is skipped - its Explorer can hold thousands of names."""
        wins = self.studio_windows()
        texts = [w["title"] for w in wins if w["title"]]
        if not wins:
            return texts
        area = lambda w: (w["rect"][2] - w["rect"][0]) * (w["rect"][3] - w["rect"][1])  # noqa: E731
        biggest = max(wins, key=area)
        for w in wins:
            if w is biggest:
                continue
            try:
                win = self.desk.window(handle=w["id"])
                for el in win.descendants()[:300]:
                    t = el.window_text()
                    if t:
                        texts.append(t)
            except Exception:  # noqa: BLE001
                continue
        return texts

    # screen ----------------------------------------------------------------------------------
    def capture(self, rect, max_width):
        img = ImageGrab.grab(bbox=tuple(rect), all_screens=True)
        scale = 1.0
        if img.width > max_width:
            scale = max_width / img.width
            img = img.resize((max_width, max(1, round(img.height * scale))))
        buf = io.BytesIO()
        img.save(buf, "PNG", optimize=True)
        return buf.getvalue(), scale

    # input -----------------------------------------------------------------------------------
    def click(self, x, y, button, double):
        pyautogui.click(x, y, clicks=2 if double else 1, interval=0.08, button=button)

    def scroll(self, x, y, clicks):
        pyautogui.moveTo(x, y)
        pyautogui.scroll(clicks * 120, x=x, y=y)  # Windows counts 120 per wheel notch

    def paste(self, text):
        try:
            saved = pyperclip.paste()
        except Exception:  # noqa: BLE001
            saved = None
        pyperclip.copy(text)
        time.sleep(0.05)
        pyautogui.hotkey("ctrl", "v")
        time.sleep(0.15)
        if saved is not None:
            try:
                pyperclip.copy(saved)
            except Exception:  # noqa: BLE001
                pass

    def press(self, key):
        names = {"escape": "esc", "pageup": "pageup", "pagedown": "pagedown"}
        parts = [names.get(p, p) for p in key.split("+")]
        pyautogui.hotkey(*parts)

    def mouse_position(self):
        p = pyautogui.position()
        return (p.x, p.y)
