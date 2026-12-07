"""Secret Co Studio Control - lets an AI (Grok Bot) see and click Roblox Studio on this PC,
safely. Start it with run.bat. See README.md.

  Ctrl+Alt+X  KILL SWITCH - closes Studio Control instantly (Full Access ends with it)
  Ctrl+Alt+P  pause / resume (also clears a payment lock)
  Ctrl+Alt+B  hover over a button and press this to make it a no-click zone (e.g. Submit)

Full Access can only be turned on here, in this window - never from Grok Bot.
"""

import logging
import os
import queue as thread_queue
import sys
import threading
import tkinter as tk
from tkinter import messagebox

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from studiocontrol import bridge as bridge_mod  # noqa: E402
from studiocontrol import netconfig  # noqa: E402
from studiocontrol.server import FULL_ACCESS_PHRASE, Controller, serve  # noqa: E402

SETTINGS = os.path.join(HERE, "control_settings.json")
LOG = os.path.join(HERE, "control.log")

logging.basicConfig(filename=LOG, level=logging.INFO, format="%(asctime)s %(message)s")
log = logging.getLogger("studiocontrol")

GREEN, RED, DARK = "#2b7a3d", "#c4161c", "#202020"
HARD_LABELS = {"prices_and_sales": "setting prices / putting items on sale",
               "buy_robux_premium": "buying Robux or Premium",
               "delete": "deleting anything"}


def kill_now():
    log.warning("Kill switch pressed")
    os._exit(3)


class App:
    def __init__(self):
        import keyboard
        import pyperclip

        from studiocontrol.driver_windows import WindowsDriver

        self.pyperclip = pyperclip
        self.s = netconfig.load(SETTINGS)
        host, err = netconfig.resolve_host(self.s)
        if err:
            r = tk.Tk()
            r.withdraw()
            messagebox.showerror("Studio Control", err)
            sys.exit(1)
        self.host = host
        self.events = thread_queue.Queue()
        self.driver = WindowsDriver()
        self.ctl = Controller(self.driver, self.s, state_dir=HERE, on_event=self._event)
        self.bridge = bridge_mod.Bridge()
        self.ctl.bridge = self.bridge
        try:
            bsrv = bridge_mod.serve(self.bridge, int(self.s["bridge_port"]))
            threading.Thread(target=bsrv.serve_forever, daemon=True).start()
        except OSError as e:
            self._event(f"Plugin bridge couldn't start on port {self.s['bridge_port']} ({e}). Grok Bot mode in the plugin won't connect.")
        self.httpd = None
        self._start_server()

        hk = self.s["hotkeys"]
        keyboard.add_hotkey(hk["kill"], kill_now)
        keyboard.add_hotkey(hk["pause"], lambda: self.ctl.set_paused(not self.ctl.paused))
        keyboard.add_hotkey(hk["zone"], lambda: self._event(self.ctl.add_zone(*self.driver.mouse_position())))

        self.root = tk.Tk()
        self.root.title("Secret Co Studio Control")
        self.root.geometry("580x760")
        self.root.attributes("-topmost", True)
        self.root.protocol("WM_DELETE_WINDOW", kill_now)
        self._build()
        self._event(f"Studio Control is ON at http://{host}:{self.s['port']} (Tailscale only). NORMAL mode.")
        self._event(f"STOP: {hk['kill']}   Pause/resume: {hk['pause']}   No-click zone at mouse: {hk['zone']}")
        self.root.after(300, self._loop)

    def _start_server(self):
        if self.httpd:
            self.httpd.shutdown()
        self.httpd = serve(self.ctl, self.s["key"], self.host, int(self.s["port"]), self.s["view_key"])
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def _event(self, text):
        print(text, flush=True)
        log.info(text)
        self.events.put(text)

    # UI -------------------------------------------------------------------------------------------
    def _build(self):
        r = self.root
        self.banner = tk.Label(r, font=("Segoe UI", 13, "bold"), fg="white", pady=10, wraplength=540)
        self.banner.pack(fill="x")

        tk.Button(r, text="STOP  (end Full Access + pause everything)", bg=RED, fg="white", activebackground="#8e0f13",
                  font=("Segoe UI", 15, "bold"), height=2, command=self.ctl.stop).pack(fill="x", padx=10, pady=(10, 4))

        row = tk.Frame(r)
        row.pack(fill="x", padx=10, pady=4)
        self.pause_btn = tk.Button(row, text="Pause", width=12, command=lambda: self.ctl.set_paused(not self.ctl.paused))
        self.pause_btn.pack(side="left")
        self.full_btn = tk.Button(row, text="Turn on Full Access…", command=self.full_dialog)
        self.full_btn.pack(side="left", padx=6, expand=True, fill="x")

        row2 = tk.Frame(r)
        row2.pack(fill="x", padx=10, pady=4)
        tk.Button(row2, text="Load upload list (copied from the plugin)", command=self.load_list).pack(side="left", expand=True, fill="x")
        tk.Button(row2, text="Clear no-click zones", command=self.clear_zones).pack(side="left", padx=(6, 0))

        conn = tk.LabelFrame(r, text="Give Grok Bot these (keep the key secret)")
        conn.pack(fill="x", padx=10, pady=6)
        self.addr_var = tk.StringVar()
        self.key_var = tk.StringVar()
        for label, var in (("Address", self.addr_var), ("Key", self.key_var)):
            line = tk.Frame(conn)
            line.pack(fill="x", padx=6, pady=2)
            tk.Label(line, text=label, width=8, anchor="w").pack(side="left")
            e = tk.Entry(line, textvariable=var, state="readonly")
            e.pack(side="left", expand=True, fill="x")
            tk.Button(line, text="Copy", command=lambda v=var: self.pyperclip.copy(v.get())).pack(side="left", padx=4)
        tk.Button(conn, text="Make a new key (the old one stops working)", command=self.new_key).pack(anchor="e", padx=6, pady=4)

        live = tk.LabelFrame(r, text="Live view for you (phone or browser on your Tailscale network)")
        live.pack(fill="x", padx=10, pady=(0, 6))
        self.live_var = tk.StringVar()
        line = tk.Frame(live)
        line.pack(fill="x", padx=6, pady=4)
        tk.Entry(line, textvariable=self.live_var, state="readonly").pack(side="left", expand=True, fill="x")
        tk.Button(line, text="Copy", command=lambda: self.pyperclip.copy(self.live_var.get())).pack(side="left", padx=4)
        tk.Button(line, text="Open", command=lambda: __import__("webbrowser").open(self.live_var.get())).pack(side="left")
        tk.Label(live, text="Shows your whole screen live, the mode and what Grok Bot did, with a STOP button. Don't give this link to Grok Bot.",
                 fg="#555", wraplength=520, justify="left").pack(anchor="w", padx=6, pady=(0, 4))
        self._show_connection()

        tk.Label(r, text="What Grok Bot does (newest at the bottom):", anchor="w").pack(fill="x", padx=10)
        self.logbox = tk.Listbox(r, font=("Consolas", 9), bg=DARK, fg="#e0e0e0")
        self.logbox.pack(fill="both", expand=True, padx=10, pady=(0, 10))

    def _show_connection(self):
        self.addr_var.set(f"http://{self.host}:{self.s['port']}")
        self.key_var.set(self.s["key"])
        if hasattr(self, "live_var"):
            self.live_var.set(f"http://{self.host}:{self.s['port']}/live?k={self.s['view_key']}")

    def _loop(self):
        self.ctl.tick()
        try:
            while True:
                t = self.events.get_nowait()
                self.logbox.insert("end", t)
                if self.logbox.size() > 500:
                    self.logbox.delete(0, 100)
                self.logbox.see("end")
        except thread_queue.Empty:
            pass
        c = self.ctl
        if c.mode == "full":
            left = c.time_left()
            when = "until you turn it off" if left is None else f"{left // 60}:{left % 60:02d} left"
            b = c.budget_text()
            scope = "see and click ANYTHING on this computer" if c.whole else "click Submit and spend Robux"
            self.banner.config(bg=RED, text=f"FULL ACCESS ON - Grok Bot can {scope}\n{when}" + (f"  ·  budget {b}" if b else ""))
            self.full_btn.config(text="Turn OFF Full Access", command=lambda: c.end_full("turned off by Noah"))
        else:
            if c.paused:
                self.banner.config(bg="#8a6d00", text="PAUSED - Grok Bot can't do anything")
            elif c.locked:
                self.banner.config(bg="#8a6d00", text="LOCKED - a payment window was seen. Deal with it, then Resume.")
            else:
                plug = "plugin connected" if self.bridge.connected() else "plugin's Grok Bot mode is off"
                self.banner.config(bg=GREEN, text=f"NORMAL - Grok Bot fills forms; YOU click Submit\n({plug})")
            self.full_btn.config(text="Turn on Full Access…", command=self.full_dialog)
        self.pause_btn.config(text="Resume" if (c.paused or c.locked) else "Pause")
        self.root.after(500, self._loop)

    # actions ----------------------------------------------------------------------------------
    def load_list(self):
        try:
            n = self.ctl.load_list(self.pyperclip.paste())
            self._event(f"Loaded the upload list ({n} items). Grok Bot can read it now.")
        except ValueError:
            messagebox.showinfo("Studio Control", "The clipboard doesn't hold the plugin's upload list.\n\nIn Studio click 'Copy list for the helper', press Ctrl+C, then click this again.", parent=self.root)

    def clear_zones(self):
        self.ctl.clear_zones()
        self._event("All no-click zones removed.")

    def new_key(self):
        if not messagebox.askyesno("New key", "Make a new key? Grok Bot will need the new one (studioctl setup).", parent=self.root):
            return
        netconfig.new_key(SETTINGS, self.s)
        self._start_server()
        self._show_connection()
        self._event("New key made - give Grok Bot the new key.")

    def full_dialog(self):
        d = tk.Toplevel(self.root)
        d.title("Turn on Full Access?")
        d.attributes("-topmost", True)
        d.grab_set()
        tk.Label(d, text="⚠ Full Access", font=("Segoe UI", 16, "bold"), fg=RED).pack(padx=16, pady=(14, 4), anchor="w")
        tk.Label(d, wraplength=440, justify="left", font=("Segoe UI", 10),
                 text="Full Access lets Grok Bot click Submit, pay upload fees in Robux, and change anything "
                      "in Studio on this account.").pack(padx=16, anchor="w")
        kept = [HARD_LABELS[k] for k in self.ctl.policy.hard_block_names()]
        tk.Label(d, wraplength=440, justify="left", fg="#555",
                 text=("Still blocked: " + ", ".join(kept) + "." if kept else "No hard blocks are on!")
                 + " (Change in control_settings.json → full_access_hard_blocks.)").pack(padx=16, pady=(6, 0), anchor="w")

        whole = tk.BooleanVar(value=bool(self.s.get("full_access_whole_computer_default", True)))
        tk.Checkbutton(d, variable=whole, wraplength=420, justify="left", fg=RED,
                       text="Whole computer: Grok Bot can see and click EVERY app and window (browser, Discord, "
                            "files...), not just Studio. Close anything private (banking, passwords, email) first.").pack(padx=16, pady=(8, 0), anchor="w")

        tk.Label(d, text="Time limit", font=("Segoe UI", 10, "bold")).pack(padx=16, pady=(10, 0), anchor="w")
        minutes = tk.StringVar(value="60")
        for text, val in (("15 minutes", "15"), ("1 hour", "60"), ("Until I turn it off", "off")):
            tk.Radiobutton(d, text=text, variable=minutes, value=val).pack(padx=24, anchor="w")

        tk.Label(d, text="Budget (optional - leave blank for no limit)", font=("Segoe UI", 10, "bold")).pack(padx=16, pady=(10, 0), anchor="w")
        bud = tk.Frame(d)
        bud.pack(padx=24, anchor="w")
        tk.Label(bud, text="Max uploads").grid(row=0, column=0, sticky="w")
        up_e = tk.Entry(bud, width=8)
        up_e.grid(row=0, column=1, padx=6)
        tk.Label(bud, text="Max Robux in fees").grid(row=1, column=0, sticky="w")
        rb_e = tk.Entry(bud, width=8)
        rb_e.grid(row=1, column=1, padx=6)
        tk.Label(d, wraplength=440, justify="left", fg="#555",
                 text="Each Submit/Pay click starts an upload; the fee is read from the window (or counted as "
                      f"{self.ctl.assumed_fee} Robux if it can't be read). When the budget is reached, Full Access ends.").pack(padx=16, anchor="w")

        tk.Label(d, text=f"Type {FULL_ACCESS_PHRASE} to continue:", font=("Segoe UI", 10, "bold")).pack(padx=16, pady=(10, 0), anchor="w")
        typed = tk.Entry(d, font=("Segoe UI", 12))
        typed.pack(padx=16, fill="x")

        def num(e):
            t = e.get().strip()
            if not t:
                return None
            if not t.isdigit() or int(t) <= 0:
                raise ValueError("Budget numbers must be whole numbers above 0 (or blank).")
            return int(t)

        def go():
            try:
                self.ctl.enable_full(typed.get(), None if minutes.get() == "off" else int(minutes.get()), num(up_e), num(rb_e),
                                     whole_computer=whole.get())
            except ValueError as e:
                messagebox.showwarning("Full Access", str(e), parent=d)
                return
            d.destroy()

        btns = tk.Frame(d)
        btns.pack(fill="x", padx=16, pady=14)
        tk.Button(btns, text="Cancel", command=d.destroy).pack(side="right")
        tk.Button(btns, text="Turn on Full Access", bg=RED, fg="white", command=go).pack(side="right", padx=6)
        typed.focus_set()

    def run(self):
        self.root.mainloop()


if __name__ == "__main__":
    if sys.platform != "win32":
        print("This runs on the Windows PC that has Roblox Studio.")
        sys.exit(1)
    App().run()
