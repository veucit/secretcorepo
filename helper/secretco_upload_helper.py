"""Secret Co Upload Helper - fills Roblox Studio's Save to Roblox form, one item at a time.

Start it with run.bat. See README.md (one page).

  Ctrl+Alt+F  fill the open Save to Roblox window
  Ctrl+Alt+N  this item is uploaded -> wait for the next window and fill it
  Ctrl+Alt+C  capture a spot (only while calibrating)
  Ctrl+Alt+X  KILL SWITCH - stops the helper instantly

It never clicks Submit unless you turn on Auto-submit by typing SUBMIT (each run), never
confirms a payment, never sets a price or puts anything on sale.
"""

import logging
import os
import queue as thread_queue
import sys
import threading
import tkinter as tk
from tkinter import messagebox, simpledialog

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from uploadhelper import config, safety  # noqa: E402
from uploadhelper.calibration import Calibration, CalibrationSession  # noqa: E402
from uploadhelper.itemqueue import Queue, QueueError  # noqa: E402
from uploadhelper.runner import Runner  # noqa: E402

SETTINGS_PATH = os.path.join(HERE, "helper_settings.json")
CAL_PATH = os.path.join(HERE, "calibration.json")
ANCHOR_PATH = os.path.join(HERE, "anchor.png")
LIST_PATH = os.path.join(HERE, "upload_list.json")
PROGRESS_PATH = os.path.join(HERE, "progress.json")
LOG_PATH = os.path.join(HERE, "helper.log")

logging.basicConfig(filename=LOG_PATH, level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger("helper")


def kill_now():
    """Kill switch: ends the process immediately, mid-click or not."""
    log.warning("Kill switch pressed")
    os._exit(3)


class App:
    def __init__(self):
        import keyboard  # Windows-only dependencies are imported here so tests don't need them
        import pyperclip

        from uploadhelper.driver_windows import WindowsDriver

        self.keyboard = keyboard
        self.pyperclip = pyperclip
        self.settings = config.load(SETTINGS_PATH)
        self.driver = WindowsDriver(self.settings, ANCHOR_PATH)
        self.cal = Calibration.load(CAL_PATH)
        self.queue = None
        self.autosubmit = safety.AutoSubmit()
        self.stop_flag = threading.Event()
        self.busy = threading.Lock()
        self.session = None
        self.runner = None
        self.messages = thread_queue.Queue()

        self.root = tk.Tk()
        self.root.title("Secret Co Upload Helper")
        self.root.attributes("-topmost", True)
        self.root.geometry("440x600")
        self._build()
        self._load_saved_list()
        self._register_hotkeys()
        self.root.after(100, self._pump)

    # UI ---------------------------------------------------------------------------------------
    def _build(self):
        hk = self.settings["hotkeys"]
        r = self.root
        self.banner = tk.Label(r, text="", font=("Segoe UI", 10, "bold"), fg="white", bg="#2b7a3d")
        self.banner.pack(fill="x")
        self.status = tk.Label(r, text="", font=("Segoe UI", 11), justify="left", anchor="w", wraplength=420)
        self.status.pack(fill="x", padx=10, pady=8)

        row = tk.Frame(r)
        row.pack(fill="x", padx=10)
        tk.Button(row, text="Load list (from clipboard)", command=self.load_list).pack(side="left", expand=True, fill="x")
        tk.Button(row, text="Calibrate", command=self.start_calibration).pack(side="left", expand=True, fill="x")

        big = ("Segoe UI", 12, "bold")
        tk.Button(r, text=f"Fill now   ({hk['fill'].title()})", font=big, height=2, command=lambda: self.run_job("fill")).pack(fill="x", padx=10, pady=(10, 4))
        tk.Button(r, text=f"Uploaded - next item   ({hk['next'].title()})", font=big, height=2, command=lambda: self.run_job("next")).pack(fill="x", padx=10, pady=4)
        tk.Button(r, text="Skip this item", command=lambda: self.run_job("skip")).pack(fill="x", padx=10, pady=4)

        self.auto_var = tk.BooleanVar(value=False)
        tk.Checkbutton(r, text="Auto-submit (clicks Submit for me - spends Robux)", variable=self.auto_var, command=self.toggle_auto).pack(anchor="w", padx=10, pady=(8, 0))

        tk.Button(r, text=f"STOP   ({hk['kill'].title()})", bg="#b3261e", fg="white", font=big, command=kill_now).pack(fill="x", padx=10, pady=8)

        tk.Label(r, text="Items (✓ = uploaded, ▶ = next). Prices are never set by the helper.", anchor="w").pack(fill="x", padx=10)
        self.listbox = tk.Listbox(r, height=10, font=("Segoe UI", 9))
        self.listbox.pack(fill="both", expand=True, padx=10, pady=(0, 10))
        self._update_banner()

    def _update_banner(self):
        if self.autosubmit.armed:
            self.banner.config(text="AUTO-SUBMIT IS ON - I will click Submit", bg="#b3261e")
        else:
            self.banner.config(text="Safe mode: I fill the form and stop before Submit", bg="#2b7a3d")

    def say(self, text):
        self.messages.put(("status", text))

    def _pump(self):
        try:
            while True:
                kind, payload = self.messages.get_nowait()
                if kind == "status":
                    self.status.config(text=payload)
                    log.info(payload.replace("\n", " | "))
                elif kind == "refresh":
                    self._refresh_list()
        except thread_queue.Empty:
            pass
        self.root.after(100, self._pump)

    def _refresh_list(self):
        self.listbox.delete(0, "end")
        if not self.queue:
            return
        for i, item in enumerate(self.queue.items):
            mark = "✓" if self.queue.is_done(i) else ("▶" if i == self.queue.current else "  ")
            price = f"  (price {item.price} - you set it)" if item.price else ""
            self.listbox.insert("end", f"{mark} {item.title}{price}")

    # list & calibration ------------------------------------------------------------------------
    def _load_saved_list(self):
        if os.path.exists(LIST_PATH):
            try:
                with open(LIST_PATH, "r", encoding="utf-8") as f:
                    self._use_list(f.read(), quiet=True)
            except (QueueError, OSError):
                pass
        if not self.queue:
            self.say("Step 1: in Studio's plugin click 'Copy list for the helper', press Ctrl+C, then click Load list.")
        elif not self.cal:
            self.say("First time: click Calibrate.")
        else:
            self.say("Ready. Open Save to Roblox for an item in Studio, then press Fill now.")

    def _use_list(self, text, quiet=False):
        q = Queue.from_text(text)
        q.load_progress(PROGRESS_PATH)
        self.queue = q
        self.runner = Runner(
            self.driver, q, self.cal, self.autosubmit, settings=self.settings,
            should_stop=self.stop_flag.is_set, on_progress=self.say, progress_path=PROGRESS_PATH,
        )
        with open(LIST_PATH, "w", encoding="utf-8") as f:
            f.write(text)
        self.messages.put(("refresh", None))
        if not quiet:
            self.say(f"Loaded {len(q.items)} items ({q.remaining()} still to upload)."
                     + ("" if self.cal else "\nNext: click Calibrate."))

    def load_list(self):
        try:
            self._use_list(self.pyperclip.paste())
        except QueueError as e:
            self.say(str(e))

    def start_calibration(self):
        cats = self.queue.categories() if self.queue else ["Hair"]
        creators = self.queue.creators() if self.queue else ["Secret Co"]
        self.session = CalibrationSession(cats, creators)
        self.say("CALIBRATING (I only watch the mouse - I won't click anything).\n\n" + self.session.prompt)

    def capture(self):
        s = self.session
        if not s or s.done:
            return
        x, y = self.driver.mouse_position()
        uia, window = self.driver.info_at(x, y)
        err = s.capture((x, y), uia=uia, window=window)
        if err:
            self.say(err + "\n\n" + s.prompt)
            return
        if s.needs_anchor and s.index == 2:
            self.driver.save_anchor(s.needs_anchor)
        if s.done:
            cal = s.cal
            cal.anchor_image = os.path.basename(ANCHOR_PATH)
            cal.screen = self.driver.screen_size()
            cal.save(CAL_PATH)
            self.cal = cal
            if self.runner:
                self.runner.cal = cal
            self.session = None
            found = "Windows can see the window" if cal.window_title else "I'll find the window by its look (screenshot)"
            self.say(f"Calibration saved ({found}).\nNow open Save to Roblox for an item and press Fill now.")
        else:
            self.say("CALIBRATING\n\n" + s.prompt)

    def toggle_auto(self):
        if self.auto_var.get():
            typed = simpledialog.askstring(
                "Turn on auto-submit?",
                "Auto-submit clicks Submit for you, which uploads the item and spends Robux.\n"
                "I'll still stop at any payment or error message.\n\nType SUBMIT to turn it on for this run:",
                parent=self.root,
            )
            if not self.autosubmit.arm(typed):
                self.auto_var.set(False)
                messagebox.showinfo("Auto-submit", "Not turned on. (You need to type SUBMIT exactly.)", parent=self.root)
        else:
            self.autosubmit.disarm()
        self._update_banner()

    # jobs ---------------------------------------------------------------------------------------
    def run_job(self, kind):
        if self.session:
            self.say("Finish calibrating first.\n\n" + self.session.prompt)
            return
        if not self.runner:
            self.say("Load the list first: in Studio click 'Copy list for the helper', Ctrl+C, then Load list.")
            return
        if not self.busy.acquire(blocking=False):
            self.say("I'm already working - wait, or press the STOP key.")
            return
        threading.Thread(target=self._job, args=(kind,), daemon=True).start()

    def _job(self, kind):
        try:
            self.stop_flag.clear()
            self.runner.cal = self.cal
            self.driver.save_clipboard()
            if kind == "fill":
                out = self.runner.fill()
            elif kind == "next":
                out = self.runner.next()
            else:
                out = self.runner.skip()
            self.driver.restore_clipboard()
            prefix = "STOPPED\n" if out.kind == "stopped" else ""
            self.say(prefix + out.message)
        except Exception as e:  # noqa: BLE001
            log.exception("job failed")
            self.say(f"STOPPED\nSomething unexpected went wrong: {e}\n(Details in helper.log)")
        finally:
            self.messages.put(("refresh", None))
            self.busy.release()

    def _register_hotkeys(self):
        hk = self.settings["hotkeys"]
        kb = self.keyboard
        kb.add_hotkey(hk["kill"], kill_now)
        kb.add_hotkey(hk["fill"], lambda: self.root.after(0, lambda: self.run_job("fill")))
        kb.add_hotkey(hk["next"], lambda: self.root.after(0, lambda: self.run_job("next")))
        kb.add_hotkey(hk["capture"], lambda: self.root.after(0, self.capture))

    def run(self):
        self.root.mainloop()


if __name__ == "__main__":
    if sys.platform != "win32":
        print("This helper runs on Windows (it drives Roblox Studio's window).")
        sys.exit(1)
    App().run()
