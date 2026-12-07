"""Secret Co Studio Control - lets an AI (Claude Code on this PC, or Grok Bot) see and click Roblox Studio,
safely. Run SecretCoStudioControl.exe (or run.bat from the source folder). See README.md.

  Ctrl+Alt+X  KILL SWITCH - closes Studio Control instantly (Full Access ends with it)
  Ctrl+Alt+P  pause / resume (also clears a payment lock)
  Ctrl+Alt+B  hover over a button and press this to make it a no-click zone (e.g. Submit)

Full Access can only be turned on here, in this window - never by the AI (it can't click this window).
"""

import logging
import os
import queue as thread_queue
import sys
import threading
import tkinter as tk
from tkinter import messagebox

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from studiocontrol import bridge as bridge_mod  # noqa: E402
from studiocontrol import bundle, netconfig  # noqa: E402
from studiocontrol.server import FULL_ACCESS_PHRASE, Controller, serve  # noqa: E402

HERE = bundle.data_dir()  # exe: %LOCALAPPDATA%\SecretCoStudioControl (kept between versions)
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
        self.hosts, self.net_note = netconfig.listen_hosts(self.s)
        self.host = self.hosts[-1]  # the Tailscale address when there is one (for an AI elsewhere)
        self.events = thread_queue.Queue()
        self.driver = WindowsDriver()
        self.ctl = Controller(self.driver, self.s, state_dir=HERE, on_event=self._event)
        self._startup_notes = []
        self.bridge = bridge_mod.Bridge()
        self.ctl.bridge = self.bridge
        try:
            bsrv = bridge_mod.serve(self.bridge, int(self.s["bridge_port"]))
            threading.Thread(target=bsrv.serve_forever, daemon=True).start()
        except OSError as e:
            self._event(f"Plugin bridge couldn't start on port {self.s['bridge_port']} ({e}). The plugin's AI helper mode won't connect.")
        self.httpds = []
        self._start_server()

        hk = self.s["hotkeys"]
        keyboard.add_hotkey(hk["kill"], kill_now)
        keyboard.add_hotkey(hk["pause"], lambda: self.ctl.set_paused(not self.ctl.paused))
        keyboard.add_hotkey(hk["zone"], lambda: self._event(self.ctl.add_zone(*self.driver.mouse_position())))

        self.root = tk.Tk()
        self.root.title(f"Secret Co Studio Control ({bundle.VERSION})")
        self.root.geometry("580x800")
        self.root.attributes("-topmost", True)
        self.root.protocol("WM_DELETE_WINDOW", kill_now)
        self._build()
        where = " and ".join(f"http://{h}:{self.s['port']}" for h in self.hosts)
        self._event(f"Studio Control is ON at {where}. NORMAL mode.")
        if self.net_note:
            self._event(self.net_note)
        self._event(f"STOP: {hk['kill']}   Pause/resume: {hk['pause']}   No-click zone at mouse: {hk['zone']}")
        self.install_plugin(quiet=True)
        self.setup_claude(quiet=True, only_if_there=True)  # keep studioctl.exe / CLAUDE.md current
        self.root.after(300, self._loop)

    def _start_server(self):
        for h in self.httpds:
            h.shutdown()
            h.server_close()  # free the port, or Windows may keep the old socket listening
        self.httpds = []
        for host in self.hosts:
            try:
                httpd = serve(self.ctl, self.s["key"], host, int(self.s["port"]), self.s["view_key"])
            except OSError as e:
                if host == "127.0.0.1":
                    raise OSError(f"Port {self.s['port']} on this PC is in use (is Studio Control already open?). {e}") from e
                self._event(f"Couldn't listen on {host}:{self.s['port']} ({e}). Only this PC can connect.")
                continue
            threading.Thread(target=httpd.serve_forever, daemon=True).start()
            self.httpds.append(httpd)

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

        cc = tk.LabelFrame(r, text="Claude Code on this PC")
        cc.pack(fill="x", padx=10, pady=6)
        ccrow = tk.Frame(cc)
        ccrow.pack(fill="x", padx=6, pady=4)
        tk.Button(ccrow, text="Set up / update Claude Code folder", command=self.setup_claude).pack(side="left")
        tk.Button(ccrow, text="Open it", command=self.open_claude_folder).pack(side="left", padx=6)
        tk.Label(cc, text=f"Makes {bundle.claude_folder()} with studioctl.exe, the key and the instructions (CLAUDE.md). "
                          "Open that folder in Claude Code and say \"start\".",
                 fg="#555", wraplength=520, justify="left").pack(anchor="w", padx=6, pady=(0, 4))

        conn = tk.LabelFrame(r, text="Or an AI on another computer (Grok Bot) - keep the key secret")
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
        keyrow = tk.Frame(conn)
        keyrow.pack(fill="x", padx=6, pady=4)
        tk.Button(keyrow, text="Copy Grok Bot prompt (address + key)", command=self.copy_prompt).pack(side="left")
        tk.Button(keyrow, text="Make a new key", command=self.new_key).pack(side="right")

        app = tk.LabelFrame(r, text="This program and the Studio plugin")
        app.pack(fill="x", padx=10, pady=(0, 6))
        arow = tk.Frame(app)
        arow.pack(fill="x", padx=6, pady=4)
        tk.Button(arow, text="Install / update Studio plugin", command=self.install_plugin).pack(side="left")
        tk.Button(arow, text="Get the newest version", command=self.newest).pack(side="left", padx=6)
        tk.Button(arow, text="Open settings folder", command=lambda: os.startfile(HERE)).pack(side="left")

        live = tk.LabelFrame(r, text="Live view for you (phone or browser on your Tailscale network)")
        live.pack(fill="x", padx=10, pady=(0, 6))
        self.live_var = tk.StringVar()
        line = tk.Frame(live)
        line.pack(fill="x", padx=6, pady=4)
        tk.Entry(line, textvariable=self.live_var, state="readonly").pack(side="left", expand=True, fill="x")
        tk.Button(line, text="Copy", command=lambda: self.pyperclip.copy(self.live_var.get())).pack(side="left", padx=4)
        tk.Button(line, text="Open", command=lambda: __import__("webbrowser").open(self.live_var.get())).pack(side="left")
        tk.Label(live, text="Shows your whole screen live, the mode and what the AI did, with a STOP button. Don't give this link to the AI.",
                 fg="#555", wraplength=520, justify="left").pack(anchor="w", padx=6, pady=(0, 4))
        self._show_connection()

        tk.Label(r, text="What the AI does (newest at the bottom):", anchor="w").pack(fill="x", padx=10)
        self.logbox = tk.Listbox(r, font=("Consolas", 9), bg=DARK, fg="#e0e0e0")
        self.logbox.pack(fill="both", expand=True, padx=10, pady=(0, 10))

    def _show_connection(self):
        self.addr_var.set(f"http://{self.host}:{self.s['port']}")
        self.key_var.set(self.s["key"])
        if hasattr(self, "live_var"):
            self.live_var.set(f"http://{self.host}:{self.s['port']}/live?k={self.s['view_key']}")

    def _loop(self):
        try:
            self._loop_once()
        except Exception:  # noqa: BLE001 - keep the window alive and updating
            log.exception("control window update failed")
        self.root.after(500, self._loop)

    def _loop_once(self):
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
            self.banner.config(bg=RED, text=f"FULL ACCESS ON - the AI can {scope}\n{when}" + (f"  ·  budget {b}" if b else ""))
            self.full_btn.config(text="Turn OFF Full Access", command=lambda: c.end_full("turned off by Noah"))
        else:
            if c.paused:
                self.banner.config(bg="#8a6d00", text="PAUSED - the AI can't do anything")
            elif c.locked:
                self.banner.config(bg="#8a6d00", text="LOCKED - a payment window was seen. Deal with it, then Resume.")
            else:
                plug = "plugin connected" if self.bridge.connected() else "plugin's AI helper mode is off"
                self.banner.config(bg=GREEN, text=f"NORMAL - the AI fills forms; YOU click Submit\n({plug})")
            self.full_btn.config(text="Turn on Full Access…", command=self.full_dialog)
        self.pause_btn.config(text="Resume" if (c.paused or c.locked) else "Pause")

    # actions ----------------------------------------------------------------------------------
    def load_list(self):
        try:
            n = self.ctl.load_list(self.pyperclip.paste())
            self._event(f"Loaded the upload list ({n} items). The AI can read it now.")
        except ValueError:
            messagebox.showinfo("Studio Control", "The clipboard doesn't hold the plugin's upload list.\n\nIn Studio click 'Copy list for the helper', press Ctrl+C, then click this again.", parent=self.root)

    def copy_prompt(self):
        try:
            self.pyperclip.copy(bundle.grok_prompt(self.addr_var.get(), self.key_var.get()))
            self._event("Grok Bot prompt copied (with the address and key). Paste it into Grok Bot.")
        except OSError as e:
            messagebox.showwarning("Studio Control", f"Couldn't read the prompt: {e}", parent=self.root)

    def setup_claude(self, quiet=False, only_if_there=False):
        folder = bundle.claude_folder()
        if only_if_there and not os.path.isdir(folder):
            return
        try:
            folder, notes = bundle.setup_claude_code(f"http://127.0.0.1:{self.s['port']}", self.s["key"], folder)
        except OSError as e:
            self._event(f"Couldn't set up the Claude Code folder: {e}")
            if not quiet:
                messagebox.showwarning("Studio Control", f"Couldn't set up the Claude Code folder:\n{e}", parent=self.root)
            return
        if notes or not quiet:
            self._event(f"Claude Code folder: {folder}" + (" (" + ", ".join(notes) + ")" if notes else " (up to date)"))
        if not quiet:
            messagebox.showinfo("Claude Code is set up",
                                f"Folder: {folder}\n\n"
                                "1. Open Claude Code in that folder (Claude desktop app: Code tab, pick the folder; "
                                "or a terminal: cd into it and run claude).\n"
                                "2. Say: start\n\n"
                                "It reads CLAUDE.md there for the rules. It can't click this window, so only you can "
                                "turn on Full Access.", parent=self.root)

    def open_claude_folder(self):
        folder = bundle.claude_folder()
        if not os.path.isdir(folder):
            self.setup_claude()
        if os.path.isdir(folder):
            os.startfile(folder)

    def install_plugin(self, quiet=False):
        try:
            status, msg = bundle.install_plugin()
        except OSError as e:
            status, msg = "error", f"Couldn't copy the Studio plugin: {e}"
        if quiet and status in ("no_plugin",):
            return
        self._event(msg)
        if not quiet and status in ("error", "no_folder", "no_plugin"):
            messagebox.showwarning("Studio Control", msg, parent=self.root)

    def newest(self):
        url = bundle.releases_url()
        if url:
            __import__("webbrowser").open(url)
            self._event(f"You have {bundle.VERSION}. Download the newest SecretCoStudioControl.exe from the page that opened, "
                        "close this one, and run the new one. Your key and settings stay.")
        else:
            self._event("This copy was run from source, so there's no download page. Ask Claude for the newest version.")

    def clear_zones(self):
        self.ctl.clear_zones()
        self._event("All no-click zones removed.")

    def new_key(self):
        if not messagebox.askyesno("New key", "Make a new key? The Claude Code folder gets it automatically; Grok Bot will need the new one (studioctl setup).", parent=self.root):
            return
        netconfig.new_key(SETTINGS, self.s)
        self._start_server()
        self._show_connection()
        self._event("New key made.")
        self.setup_claude(quiet=True, only_if_there=True)

    def full_dialog(self):
        d = tk.Toplevel(self.root)
        d.title("Turn on Full Access?")
        d.attributes("-topmost", True)
        d.grab_set()
        tk.Label(d, text="⚠ Full Access", font=("Segoe UI", 16, "bold"), fg=RED).pack(padx=16, pady=(14, 4), anchor="w")
        tk.Label(d, wraplength=440, justify="left", font=("Segoe UI", 10),
                 text="Full Access lets the AI click Submit, pay upload fees in Robux, and change anything "
                      "in Studio on this account.").pack(padx=16, anchor="w")
        kept = [HARD_LABELS[k] for k in self.ctl.policy.hard_block_names()]
        tk.Label(d, wraplength=440, justify="left", fg="#555",
                 text=("Still blocked: " + ", ".join(kept) + "." if kept else "No hard blocks are on!")
                 + " (Change in control_settings.json → full_access_hard_blocks.)").pack(padx=16, pady=(6, 0), anchor="w")

        whole = tk.BooleanVar(value=bool(self.s.get("full_access_whole_computer_default", True)))
        tk.Checkbutton(d, variable=whole, wraplength=420, justify="left", fg=RED,
                       text="Whole computer: the AI can see and click EVERY app and window (browser, Discord, "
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


def selftest():
    """Used by the GitHub build: everything the exe needs is packed in and imports."""
    import keyboard  # noqa: F401
    import pyperclip  # noqa: F401

    from studiocontrol.driver_windows import WindowsDriver  # noqa: F401
    for rel in ("client/studioctl.py", "GROK_BOT_PROMPT.md", "CLAUDE_CODE.md", "tools/studioctl.exe", "plugin/" + bundle.PLUGIN_FILE):
        if not os.path.exists(bundle.resource(rel)):
            raise SystemExit(f"missing packed file: {rel}")
    if "ADDRESS" in bundle.grok_prompt("http://x", "k"):
        raise SystemExit("prompt placeholders not filled")
    with open(os.path.join(os.environ.get("SELFTEST_OUT", "."), "selftest.txt"), "w") as f:
        f.write("ok " + bundle.VERSION)


if __name__ == "__main__":
    if "--selftest" in sys.argv:
        selftest()
        sys.exit(0)
    if sys.platform != "win32":
        print("This runs on the Windows PC that has Roblox Studio.")
        sys.exit(1)
    try:
        app = App()
    except Exception as e:  # noqa: BLE001 - the exe has no console: show the problem instead of vanishing
        log.exception("Studio Control couldn't start")
        r = tk.Tk()
        r.withdraw()
        messagebox.showerror("Studio Control couldn't start", f"{e}\n\nDetails are in {LOG}.")
        sys.exit(1)
    app.run()
