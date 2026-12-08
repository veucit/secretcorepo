"""Real screen work on Windows. Only ever looks at / acts on Roblox Studio's own windows."""

import ctypes
import os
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
import sys

# UI Automation is COM. Put this program in the multithreaded apartment BEFORE pywinauto/comtypes
# load, so the HTTP request threads (and Windows OCR) can use the same UI Automation object.
sys.coinit_flags = 0  # COINIT_MULTITHREADED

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

# Off: with it on, a mouse resting in a screen corner makes EVERY action fail. Emergency stop is the
# STOP button / Ctrl+Alt+X (and the live view's STOP).
pyautogui.FAILSAFE = False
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

    def all_windows(self):
        """Every visible window with a title (whole-computer Full Access)."""
        out = []
        fg = self.foreground_id()
        pids = self._studio_pids()

        def visit(hwnd, _):
            if not win32gui.IsWindowVisible(hwnd) or win32gui.IsIconic(hwnd):
                return True
            title = win32gui.GetWindowText(hwnd)
            l, t, r, b = win32gui.GetWindowRect(hwnd)
            if not title or r - l < 40 or b - t < 30:
                return True
            out.append({"id": int(hwnd), "title": title, "rect": [l, t, r, b], "foreground": hwnd == fg,
                        "studio": self._pid(hwnd) in pids, "own": self._pid(hwnd) == os.getpid()})
            return True

        win32gui.EnumWindows(visit, None)
        return out

    def screen_rect(self):
        u = ctypes.windll.user32
        x, y = u.GetSystemMetrics(76), u.GetSystemMetrics(77)
        return [x, y, x + u.GetSystemMetrics(78), y + u.GetSystemMetrics(79)]

    def root_at(self, x, y):
        try:
            h = win32gui.WindowFromPoint((int(x), int(y)))
            root = win32gui.GetAncestor(h, GA_ROOT) or h
            return {"id": int(root), "title": win32gui.GetWindowText(root), "rect": list(win32gui.GetWindowRect(root)), "studio": self._is_studio(root),
                    "own": self._pid(root) == os.getpid()}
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
        """Bring a window to the front. Windows refuses SetForegroundWindow from a program that isn't
        in front (here: Studio Control, while Claude Code's window is), so try the usual ways in turn."""
        try:
            if win32gui.IsIconic(window_id):
                win32gui.ShowWindow(window_id, win32con.SW_RESTORE)
        except Exception:  # noqa: BLE001
            pass
        for how in (self._focus_plain, self._focus_attached, self._focus_after_input, self._focus_taskbar):
            try:
                how(window_id)
            except Exception:  # noqa: BLE001
                pass
            time.sleep(0.2)
            if self.foreground_id() == window_id:
                return True
        return False

    @staticmethod
    def _focus_plain(hwnd):
        HwndWrapper(hwnd).set_focus()

    @staticmethod
    def _focus_attached(hwnd):
        # share input with the window in front for a moment: then Windows lets us hand over focus
        u = ctypes.windll.user32
        fg = u.GetForegroundWindow()
        me = ctypes.windll.kernel32.GetCurrentThreadId()
        other = u.GetWindowThreadProcessId(fg, None) if fg else 0
        attached = bool(other and other != me and u.AttachThreadInput(me, other, True))
        try:
            u.BringWindowToTop(hwnd)
            u.SetForegroundWindow(hwnd)
        finally:
            if attached:
                u.AttachThreadInput(me, other, False)

    def _focus_taskbar(self, hwnd):
        """What works when Windows refuses every other way: press Studio's taskbar button (as a person
        would), through UI Automation. Only when Studio isn't already in front - pressing the button
        of the window in front would minimise it."""
        if self.foreground_id() == hwnd or self.studio_in_front():
            return
        for cls in ("Shell_TrayWnd", "Shell_SecondaryTrayWnd"):
            try:
                bars = self.desk.windows(class_name=cls)
            except Exception:  # noqa: BLE001
                continue
            for bar in bars:
                try:
                    buttons = bar.descendants(control_type="Button")
                except Exception:  # noqa: BLE001
                    continue
                for btn in buttons:
                    name = (btn.element_info.name or "").strip().lower()
                    if not name.startswith("roblox studio"):
                        continue
                    try:
                        btn.iface_invoke.Invoke()
                    except Exception:  # noqa: BLE001
                        try:
                            btn.click_input()
                        except Exception:  # noqa: BLE001
                            continue
                    time.sleep(0.4)
                    if self.foreground_id() != hwnd:
                        # Studio is in front now (maybe another of its windows): hand over within Studio
                        try:
                            self._focus_attached(hwnd)
                        except Exception:  # noqa: BLE001
                            pass
                    return

    @staticmethod
    def _focus_after_input(hwnd):
        # Input from this program counts as "the user's last input", which unlocks focus. Use a key
        # no program uses (0xE8 is unassigned), never Alt: Alt opens menu bars in other apps.
        u = ctypes.windll.user32
        VK_UNASSIGNED, KEYUP = 0xE8, 0x0002
        u.keybd_event(VK_UNASSIGNED, 0, 0, 0)
        u.keybd_event(VK_UNASSIGNED, 0, KEYUP, 0)
        u.SetForegroundWindow(hwnd)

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
                    t = el.element_info.name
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

    def capture(self, window_id, rect, max_width, fmt="png"):
        img = None
        if window_id:
            try:
                img = self._print_window(window_id, rect)
            except Exception:  # noqa: BLE001
                img = None
            if img is None and self.foreground_id() != window_id:
                self.focus(window_id)  # fall back to the screen, with the window in front
        if img is None:
            img = ImageGrab.grab(bbox=tuple(rect), all_screens=True)
        scale = 1.0
        if img.width > max_width:
            scale = max_width / img.width
            img = img.resize((max_width, max(1, round(img.height * scale))))
        buf = io.BytesIO()
        if fmt == "jpeg":
            img.convert("RGB").save(buf, "JPEG", quality=72, optimize=True)
        else:
            img.save(buf, "PNG", optimize=True)
        return buf.getvalue(), scale

    def signature(self, window_id, rect):
        """A tiny greyscale thumbnail, to notice when a window changes (for `wait`)."""
        img = None
        try:
            img = self._print_window(window_id, rect) if window_id else None
        except Exception:  # noqa: BLE001
            img = None
        if img is None:
            img = ImageGrab.grab(bbox=tuple(rect), all_screens=True)
        small = img.convert("L").resize((48, 32))
        return bytes(v // 16 for v in small.tobytes())  # coarse, so a blinking cursor doesn't count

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
            main = self._main_window()
            before = {w["id"] for w in self.studio_windows()}
            try:
                combo.expand()
            except Exception:  # noqa: BLE001
                combo.click_input()
            time.sleep(0.4)
            want = option.strip().lower()
            items = []
            # Qt puts the open list in its own small pop-up window: only NEW windows, never the main one
            popups = [self.desk.window(handle=w["id"]) for w in self.studio_windows()
                      if w["id"] != window_id and w["id"] not in before and not (main and w["id"] == main["id"])]
            for scope in [combo, *popups]:
                try:
                    items = [i for i in scope.descendants(control_type="ListItem") if (i.element_info.name or "").strip()]
                except Exception:  # noqa: BLE001
                    items = []
                if items:
                    break
            names = [(i, i.element_info.name.strip().lower()) for i in items]
            hit = next((i for i, n in names if n == want), None) or \
                next((i for i, n in names if n.startswith(want)), None) or \
                next((i for i, n in names if want in n), None)
            if hit is None:
                try:
                    combo.collapse()
                except Exception:  # noqa: BLE001
                    pyautogui.press("esc")
                return None
            chosen = hit.element_info.name
            try:
                hit.iface_scroll_item.ScrollIntoView()
            except Exception:  # noqa: BLE001
                pass
            try:
                hit.click_input()  # Qt only commits a choice on a click (selecting the row isn't enough)
            except Exception:  # noqa: BLE001
                try:
                    hit.select()
                    pyautogui.press("enter")
                except Exception:  # noqa: BLE001
                    return None
            time.sleep(0.3)
            # read it back: the combo shows its current choice as its value or name
            shown = ""
            for get in (lambda: combo.iface_value.CurrentValue, lambda: combo.element_info.name, lambda: combo.window_text()):
                try:
                    shown = (get() or "").strip()
                except Exception:  # noqa: BLE001
                    shown = ""
                if shown:
                    break
            if shown and chosen.strip().lower() not in shown.lower() and want not in shown.lower():
                return None
            return {"chosen": chosen}
        except Exception:  # noqa: BLE001
            return None

    # fill-item helpers ------------------------------------------------------------------------
    def _main_window(self):
        wins = self.studio_windows()
        if not wins:
            return None
        named = [w for w in wins if (w["title"] or "").strip().lower().endswith("roblox studio")]
        return max(named or wins, key=lambda w: (w["rect"][2] - w["rect"][0]) * (w["rect"][3] - w["rect"][1]))

    _PANE_TYPES = ("Pane", "Window", "Group", "Custom", "Tab", "TabItem", "Document")

    @staticmethod
    def _ancestor_names(info, limit=40):
        names, cur = [], info.parent
        while cur is not None and len(names) < limit:
            names.append((cur.name or "").strip().lower())
            cur = cur.parent
        return names

    def _explorer_trees(self, win):
        """Only the Explorer pane's tree(s). Properties rows are TreeItems too (its Name row shows the
        item's name), so a tree inside a pane called Properties is never used. The name filter runs
        inside Windows (one call), not element by element - Studio has thousands of elements."""
        trees = []
        try:
            for pane in win.descendants(title="Explorer"):
                if pane.element_info.control_type in self._PANE_TYPES:
                    for t in pane.descendants(control_type="Tree"):
                        names = [(t.element_info.name or "").strip().lower()] + self._ancestor_names(t.element_info, 12)
                        if not any(n.startswith("properties") for n in names):
                            trees.append(t)
        except Exception:  # noqa: BLE001
            trees = []
        # No guessing when the Explorer pane isn't found: Studio's newer Explorer doesn't show its
        # rows to Windows at all, and the Properties panel's Name / Parent rows carry the item's
        # name - those must never be taken for the item. fill-item then reads the screen instead.
        out, seen = [], set()
        for t in trees:
            k = t.element_info.runtime_id
            k = tuple(k) if isinstance(k, (list, tuple)) else id(t)
            if k not in seen:
                seen.add(k)
                out.append(t)
        return out

    @staticmethod
    def _visible_in(item, tree_rect):
        """A row Windows lists can be scrolled out of view: only rows inside the tree's box count."""
        r = item.rectangle()
        if r.width() <= 0 or r.height() <= 0:
            return None
        if r.top < tree_rect.top or r.bottom > tree_rect.bottom or r.left >= tree_rect.right:
            return None
        try:
            if item.element_info.element.CurrentIsOffscreen:
                return None
        except Exception:  # noqa: BLE001
            pass
        return [r.left, r.top, r.right, r.bottom]

    # Studio's right-click menus are their own small windows (often with an empty shadow window
    # next to them). Read them the way `text` does - every element, filtered here - because a
    # search filtered inside Windows ("only MenuItems") finds nothing in some of Qt's menus.
    MENU_TYPES = ("MenuItem", "Button", "Text", "ListItem", "Custom")

    def menu_entries(self, limit=300):
        """[(name, control_type, [l, t, r, b])] in every open Studio window except the main one."""
        main = self._main_window()
        out = []
        for w in self.studio_windows():
            if main and w["id"] == main["id"]:
                continue
            try:
                for el in self.desk.window(handle=w["id"]).descendants()[:limit]:
                    info = el.element_info
                    name = (info.name or "").strip()
                    if not name or info.control_type not in self.MENU_TYPES:
                        continue
                    r = info.rectangle
                    if r.right - r.left > 0 and r.bottom - r.top > 0:
                        out.append((name, info.control_type, [r.left, r.top, r.right, r.bottom]))
            except Exception:  # noqa: BLE001
                continue
        return out

    def menu_items(self):
        """Names in any open context menu (to say what the menu offered)."""
        return [n for n, _, _ in self.menu_entries()][:30]

    def explorer_selected(self):
        """Screen rect of the selected row in Studio's Explorer, or None."""
        main = self._main_window()
        if not main:
            return None
        try:
            win = self.desk.window(handle=main["id"])
            for tree in self._explorer_trees(win):
                tr = tree.rectangle()
                items = []
                try:  # the tree's own selection list (one call)
                    from pywinauto.controls.uiawrapper import UIAWrapper
                    from pywinauto.uia_element_info import UIAElementInfo
                    sel = tree.iface_selection.GetCurrentSelection()
                    items = [UIAWrapper(UIAElementInfo(sel.GetElement(i))) for i in range(sel.Length)]
                except Exception:  # noqa: BLE001
                    items = [i for i in tree.descendants(control_type="TreeItem") if self._safe_selected(i)]
                for item in items:
                    rect = self._visible_in(item, tr)
                    if rect:
                        return rect
        except Exception:  # noqa: BLE001
            return None
        return None

    @staticmethod
    def _safe_selected(item):
        try:
            return item.is_selected()
        except Exception:  # noqa: BLE001
            return False

    def explorer_rows(self, name):
        """Every visible Explorer row called `name`: [{"rect", "ancestors": [parent names, nearest last]}]."""
        main = self._main_window()
        out = []
        if not main:
            return out
        want = (name or "").strip().lower()
        try:
            win = self.desk.window(handle=main["id"])
            for tree in self._explorer_trees(win):
                tr = tree.rectangle()
                try:
                    found = list(tree.descendants(control_type="TreeItem", title=name))  # exact name, inside Windows
                except Exception:  # noqa: BLE001
                    found = []
                if not found:  # different capitals / spaces: compare ourselves
                    found = [i for i in tree.descendants(control_type="TreeItem")
                             if (i.element_info.name or "").strip().lower() == want]
                labels = self._property_labels(tree) if found else []
                for item in found:
                    try:
                        rect = self._visible_in(item, tr)
                        if not rect:
                            continue
                        if self._beside_label(rect, labels):  # a Properties value ("Name: <title>")
                            continue
                        anc, cur = [], item.element_info.parent
                        while cur is not None and cur.control_type == "TreeItem" and len(anc) < 30:
                            anc.insert(0, cur.name or "")
                            cur = cur.parent
                        out.append({"rect": rect, "ancestors": anc})
                    except Exception:  # noqa: BLE001
                        continue
        except Exception:  # noqa: BLE001
            return out
        return out

    PROPERTY_LABELS = ("Name", "Parent")

    def _property_labels(self, root):
        out = []
        for lb in self.PROPERTY_LABELS:
            try:
                for el in root.descendants(control_type="TreeItem", title=lb):
                    r = el.rectangle()
                    out.append([r.left, r.top, r.right, r.bottom])
            except Exception:  # noqa: BLE001
                continue
        return out

    @staticmethod
    def _beside_label(rect, labels):
        cy = (rect[1] + rect[3]) / 2
        return any(abs(cy - (lb[1] + lb[3]) / 2) <= 8 and lb[2] <= rect[0] + 4 and rect[0] - lb[2] < 400 for lb in labels)

    def named_elements(self, name):
        """Screen rects of every element in Studio's main window with exactly this name (the
        Properties panel's rows, the plugin's own text...): reading the screen must skip these."""
        main = self._main_window()
        out = []
        if not main:
            return out
        try:
            win = self.desk.window(handle=main["id"])
            for el in win.descendants(title=name):
                r = el.rectangle()
                if r.width() > 0 and r.height() > 0:
                    out.append([r.left, r.top, r.right, r.bottom])
        except Exception:  # noqa: BLE001
            return out
        return out

    def find_menu_item(self, prefixes):
        """Screen rect of an open menu item starting with one of `prefixes` (MenuItems first)."""
        want = [p.lower() for p in prefixes]
        hits = [(ct != "MenuItem", rect) for n, ct, rect in self.menu_entries()
                if any(n.lower().startswith(p) for p in want)]
        return min(hits, key=lambda h: h[0])[1] if hits else None

    def _labelled(self, win, ctype, labels):
        want = [lb.strip().lower() for lb in labels]
        types = ["Edit", "Document"] if ctype == "Edit" else [ctype]
        ctrls = []
        for t in types:
            try:
                ctrls += list(win.descendants(control_type=t))
            except Exception:  # noqa: BLE001
                pass
        for c in ctrls:  # named after the label
            n = (c.element_info.name or "").strip().lower()
            if any(n == w or n.startswith(w) for w in want):
                return c
        if ctype == "Button":
            return None
        texts = [t for t in win.descendants(control_type="Text")
                 if any((t.element_info.name or "").strip().lower().startswith(w) for w in want)]
        best, best_d = None, None
        for t in texts:
            lr = t.rectangle()
            for c in ctrls:
                cr = c.rectangle()
                # the box sits right of its label or just under it - not somewhere further down the form
                if cr.top + 5 < lr.top or cr.top > lr.bottom + 60 or cr.right < lr.left:
                    continue
                d = abs(cr.left - lr.left) + abs(cr.top - lr.top)
                if d > 600:
                    continue
                if best_d is None or d < best_d:
                    best, best_d = c, d
        return best

    _TYPES = {"edit": "Edit", "combo": "ComboBox", "button": "Button"}

    def find_control(self, window_id, kind, labels):
        try:
            c = self._labelled(self.desk.window(handle=window_id), self._TYPES[kind], labels)
            if c is None:
                return None
            r = c.rectangle()
            return {"rect": [r.left, r.top, r.right, r.bottom], "name": c.element_info.name or ""}
        except Exception:  # noqa: BLE001
            return None

    def control_value(self, window_id, kind, labels):
        try:
            c = self._labelled(self.desk.window(handle=window_id), self._TYPES[kind], labels)
            if c is None:
                return None
            try:
                return c.iface_value.CurrentValue
            except Exception:  # noqa: BLE001
                return c.window_text()
        except Exception:  # noqa: BLE001
            return None

    def set_text(self, window_id, labels, text):
        """Put text straight into a box through Windows (no clipboard, no keys). True if it stuck."""
        try:
            c = self._labelled(self.desk.window(handle=window_id), "Edit", labels)
            if c is None:
                return False
            c.iface_value.SetValue(text)
            time.sleep(0.15)
            got = c.iface_value.CurrentValue or ""
            return " ".join(got.split()) == " ".join(text.split())
        except Exception:  # noqa: BLE001
            return False

    def ocr(self, rect):
        if not HAVE_OCR:
            return None
        try:
            img = ImageGrab.grab(bbox=tuple(rect), all_screens=True).convert("RGBA")
            scale = 1.0
            limit = 2600  # Windows OCR's biggest image side
            if max(img.width, img.height) > limit:
                scale = limit / max(img.width, img.height)
                img = img.resize((max(1, int(img.width * scale)), max(1, int(img.height * scale))))
            elif max(img.width, img.height) < 700:  # a small pop-up menu: OCR reads big text better
                scale = 3.0
                img = img.resize((img.width * 3, img.height * 3))
            out = asyncio.run(self._ocr(img, rect, scale))
            return out
        except Exception:  # noqa: BLE001
            return None

    # Windows' own Open dialog (Studio's file picker) ---------------------------------------
    def is_file_dialog(self, hwnd):
        try:
            return win32gui.GetClassName(int(hwnd)) == "#32770"
        except Exception:  # noqa: BLE001
            return False

    def _dialog_parts(self, hwnd):
        dlg = self.desk.window(handle=int(hwnd))
        box = None
        for e in dlg.descendants(control_type="Edit"):
            aid = e.element_info.automation_id or ""
            name = (e.element_info.name or "").lower()
            if aid == "1148" or name.startswith("file name"):
                box = e
                break
        opener = None
        for b in dlg.descendants(control_type="Button"):
            if (b.element_info.automation_id or "") == "1":
                opener = b
                break
        cancel = None
        for b in dlg.descendants(control_type="Button"):
            if (b.element_info.automation_id or "") == "2":
                cancel = b
                break
        return box, opener, cancel

    def file_dialog_submit(self, hwnd, text):
        """Type into the dialog's "File name" box and press its Open button (never Enter). A folder
        path makes it go to that folder; quoted names pick those files there."""
        try:
            box, opener, _ = self._dialog_parts(hwnd)
            if not box or not opener:
                return False
            try:
                box.iface_value.SetValue(text)
            except Exception:  # noqa: BLE001
                box.set_edit_text(text)
            time.sleep(0.2)
            try:
                opener.iface_invoke.Invoke()
            except Exception:  # noqa: BLE001
                opener.click_input()
            return True
        except Exception:  # noqa: BLE001
            return False

    def file_dialog_cancel(self, hwnd):
        try:
            _, _, cancel = self._dialog_parts(hwnd)
            if cancel:
                cancel.iface_invoke.Invoke()
                return True
        except Exception:  # noqa: BLE001
            pass
        return False

    def ocr_spot(self, rect):
        """A small strip around a click spot (the safety check in Studio-drawn pop-ups)."""
        return self.ocr(rect)

    async def _ocr(self, img, rect, scale=1.0):
        writer = DataWriter()
        writer.write_bytes(img.tobytes("raw", "BGRA"))  # Windows OCR wants BGRA8 (or Gray8)
        bmp = SoftwareBitmap.create_copy_from_buffer(writer.detach_buffer(), BitmapPixelFormat.BGRA8, img.width, img.height)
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
            out.append((line.text, (int(rect[0] + l / scale), int(rect[1] + t / scale), int(rect[0] + r / scale), int(rect[1] + b / scale))))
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
        for _ in range(5):  # the clipboard can be busy (another app has it open)
            try:
                pyperclip.copy(text)
                break
            except Exception:  # noqa: BLE001
                time.sleep(0.1)
        time.sleep(0.05)
        pyautogui.hotkey("ctrl", "v")
        time.sleep(0.5)  # Studio reads the clipboard when it gets to the Ctrl+V - give it time
        if saved:
            try:
                pyperclip.copy(saved)
            except Exception:  # noqa: BLE001
                pass

    def press(self, key):
        names = {"escape": "esc", "pageup": "pageup", "pagedown": "pagedown"}
        parts = [names.get(p, p) for p in key.split("+")]
        pyautogui.hotkey(*parts)

    def move(self, x, y):
        pyautogui.moveTo(x, y)

    def mouse_position(self):
        p = pyautogui.position()
        return (p.x, p.y)
