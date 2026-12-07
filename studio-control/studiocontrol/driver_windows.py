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

import asyncio

import psutil
import pyautogui
import pyperclip
import win32con
import win32gui
import win32process
import win32ui
from PIL import Image, ImageGrab
from pywinauto import Desktop
from pywinauto.controls.hwndwrapper import HwndWrapper

pyautogui.FAILSAFE = True  # slam the mouse into a screen corner = emergency stop
pyautogui.PAUSE = 0.05

GA_ROOT = 2
PW_RENDERFULLCONTENT = 2

try:  # Windows' built-in OCR (optional: only for `select` when UI Automation can't see a list)
    from winsdk.windows.globalization import Language  # noqa: F401
    from winsdk.windows.graphics.imaging import BitmapPixelFormat, SoftwareBitmap
    from winsdk.windows.media.ocr import OcrEngine
    from winsdk.windows.storage.streams import DataWriter

    HAVE_OCR = True
except Exception:  # noqa: BLE001
    HAVE_OCR = False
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

    def foreground_id(self):
        fg = win32gui.GetForegroundWindow()
        return int(win32gui.GetAncestor(fg, GA_ROOT) or fg) if fg else None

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
    def _print_window(self, hwnd, rect):
        """The window's own pixels (PrintWindow), even if another app covers it."""
        w, h = rect[2] - rect[0], rect[3] - rect[1]
        hdc = win32gui.GetWindowDC(hwnd)
        src = win32ui.CreateDCFromHandle(hdc)
        mem = src.CreateCompatibleDC()
        bmp = win32ui.CreateBitmap()
        try:
            bmp.CreateCompatibleBitmap(src, w, h)
            mem.SelectObject(bmp)
            ok = ctypes.windll.user32.PrintWindow(hwnd, mem.GetSafeHdc(), PW_RENDERFULLCONTENT)
            info = bmp.GetInfo()
            img = Image.frombuffer("RGB", (info["bmWidth"], info["bmHeight"]), bmp.GetBitmapBits(True), "raw", "BGRX", 0, 1)
        finally:
            win32gui.DeleteObject(bmp.GetHandle())
            mem.DeleteDC()
            src.DeleteDC()
            win32gui.ReleaseDC(hwnd, hdc)
        if not ok:
            return None
        # A fully black/one-colour result means the window didn't draw (some GPU views) - fall back.
        extrema = img.convert("L").getextrema()
        if extrema[0] == extrema[1]:
            return None
        return img

    def capture(self, window_id, rect, max_width):
        img = None
        try:
            img = self._print_window(window_id, rect)
        except Exception:  # noqa: BLE001
            img = None
        if img is None:  # fall back to the screen, with the window brought to the front first
            if self.foreground_id() != window_id:
                self.focus(window_id)
            img = ImageGrab.grab(bbox=tuple(rect), all_screens=True)
        scale = 1.0
        if img.width > max_width:
            scale = max_width / img.width
            img = img.resize((max_width, max(1, round(img.height * scale))))
        buf = io.BytesIO()
        img.save(buf, "PNG", optimize=True)
        return buf.getvalue(), scale

    # UI Automation ---------------------------------------------------------------------------
    def window_elements(self, window_id, limit=1500):
        out = []
        try:
            win = self.desk.window(handle=window_id)
            for el in win.descendants()[:limit]:
                try:
                    info = el.element_info
                    r = info.rectangle
                    item = {"type": info.control_type, "name": info.name or "", "automation_id": info.automation_id or "",
                            "rect": [r.left, r.top, r.right, r.bottom]}
                    try:
                        if info.control_type in ("Edit", "ComboBox", "Document"):
                            v = el.iface_value.CurrentValue
                            if v:
                                item["value"] = v
                    except Exception:  # noqa: BLE001
                        pass
                    if item["name"] or item.get("value") or info.control_type in ("Edit", "ComboBox", "Button"):
                        out.append(item)
                except Exception:  # noqa: BLE001
                    continue
        except Exception:  # noqa: BLE001
            return []
        return out

    def _find_combo(self, win, label):
        want = (label or "").strip().lower()
        combos = win.descendants(control_type="ComboBox")
        for c in combos:  # named after its label
            if want and (c.element_info.name or "").strip().lower().startswith(want):
                return c
        if not want:
            return combos[0] if len(combos) == 1 else None
        # A Text label with that name: take the combo closest below/right of it
        labels = [t for t in win.descendants(control_type="Text") if (t.element_info.name or "").strip().lower().startswith(want)]
        best, best_d = None, None
        for t in labels:
            lr = t.rectangle()
            for c in combos:
                cr = c.rectangle()
                if cr.top + 5 < lr.top:
                    continue
                d = abs(cr.left - lr.left) + abs(cr.top - lr.top)
                if best_d is None or d < best_d:
                    best, best_d = c, d
        return best

    def select_uia(self, window_id, label, option):
        try:
            win = self.desk.window(handle=window_id)
            combo = self._find_combo(win, label)
            if combo is None:
                return None
            try:
                combo.expand()
            except Exception:  # noqa: BLE001
                combo.click_input()
            time.sleep(0.3)
            want = option.strip().lower()
            items = []
            # Qt often puts the open list in its own small pop-up window of Studio
            popups = [self.desk.window(handle=w["id"]) for w in self.studio_windows() if w["id"] != window_id]
            for scope in [combo, *popups]:
                try:
                    items = [i for i in scope.descendants(control_type="ListItem") if (i.element_info.name or "").strip()]
                except Exception:  # noqa: BLE001
                    items = []
                if items:
                    break
            hit = next((i for i in items if i.element_info.name.strip().lower() == want), None) or \
                next((i for i in items if i.element_info.name.strip().lower().startswith(want)), None)
            if hit is None:
                try:
                    combo.collapse()
                except Exception:  # noqa: BLE001
                    pyautogui.press("esc")
                return None
            try:
                hit.iface_scroll_item.ScrollIntoView()
            except Exception:  # noqa: BLE001
                pass
            try:
                hit.select()
            except Exception:  # noqa: BLE001
                hit.click_input()
            try:
                combo.collapse()
            except Exception:  # noqa: BLE001
                pass
            return {"chosen": hit.element_info.name}
        except Exception:  # noqa: BLE001
            return None

    def ocr(self, rect):
        if not HAVE_OCR:
            return None
        img = ImageGrab.grab(bbox=tuple(rect), all_screens=True).convert("RGBA")
        return asyncio.run(self._ocr(img, rect))

    async def _ocr(self, img, rect):
        writer = DataWriter()
        writer.write_bytes(img.tobytes())
        bmp = SoftwareBitmap.create_copy_from_buffer(writer.detach_buffer(), BitmapPixelFormat.RGBA8, img.width, img.height)
        engine = OcrEngine.try_create_from_user_profile_languages()
        if engine is None:
            return None
        res = await engine.recognize_async(bmp)
        out = []
        for line in res.lines:
            ws = list(line.words)
            if not ws:
                continue
            l = min(w.bounding_rect.x for w in ws)
            t = min(w.bounding_rect.y for w in ws)
            r = max(w.bounding_rect.x + w.bounding_rect.width for w in ws)
            b = max(w.bounding_rect.y + w.bounding_rect.height for w in ws)
            out.append((line.text, (int(rect[0] + l), int(rect[1] + t), int(rect[0] + r), int(rect[1] + b))))
        return out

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
