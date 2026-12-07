"""Secret Co Studio Control - lets an AI (Grok Bot) see and click Roblox Studio on this PC,
safely. Start it with run.bat. See README.md.

  Ctrl+Alt+X  KILL SWITCH - stops it instantly
  Ctrl+Alt+P  pause / resume (also clears a payment lock)
  Ctrl+Alt+B  hover over a button and press this to make it a no-click zone (e.g. Submit)

Type in this window:  list   (load the upload list you copied from the plugin)
                      key    (show the connection details again)
                      newkey (make a new secret key - the old one stops working)
                      zones clear | pause | resume | quit
"""

import logging
import os
import sys
import threading

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from studiocontrol import netconfig  # noqa: E402
from studiocontrol.server import Controller, serve  # noqa: E402

SETTINGS = os.path.join(HERE, "control_settings.json")
LOG = os.path.join(HERE, "control.log")

logging.basicConfig(filename=LOG, level=logging.INFO, format="%(asctime)s %(message)s")
log = logging.getLogger("studiocontrol")


def say(text):
    print(text, flush=True)
    log.info(text)


def kill_now():
    log.warning("Kill switch pressed")
    os._exit(3)


def show_connection(host, port, key):
    print()
    print("=" * 70)
    print(" Give Grok Bot these (paste them into the setup prompt in README.md):")
    print(f"   Address: http://{host}:{port}")
    print(f"   Key:     {key}")
    print(" Anyone with the key AND access to your Tailscale network can click Studio.")
    print(" Type 'newkey' to change it.")
    print("=" * 70)
    print()


def main():
    if sys.platform != "win32":
        print("This runs on the Windows PC that has Roblox Studio.")
        sys.exit(1)

    import keyboard
    import pyperclip

    from studiocontrol.driver_windows import WindowsDriver

    s = netconfig.load(SETTINGS)
    host, err = netconfig.resolve_host(s)
    if err:
        print(err)
        input("Press Enter to close.")
        sys.exit(1)

    driver = WindowsDriver()
    ctl = Controller(driver, s, state_dir=HERE, on_event=say)
    httpd = serve(ctl, s["key"], host, int(s["port"]))
    threading.Thread(target=httpd.serve_forever, daemon=True).start()

    hk = s["hotkeys"]
    keyboard.add_hotkey(hk["kill"], kill_now)
    keyboard.add_hotkey(hk["pause"], lambda: ctl.set_paused(not ctl.paused))
    keyboard.add_hotkey(hk["zone"], lambda: say(ctl.add_zone(*driver.mouse_position())))

    say(f"Studio Control is ON at http://{host}:{s['port']} (Tailscale only).")
    say(f"STOP: {hk['kill']}   Pause/resume: {hk['pause']}   No-click zone at mouse: {hk['zone']}")
    show_connection(host, s["port"], s["key"])
    say("Every action the AI takes is shown here. Type 'list' after copying the upload list in the plugin.")

    while True:
        try:
            cmd = input("> ").strip().lower()
        except EOFError:
            cmd = "quit"
        if cmd == "list":
            try:
                n = ctl.load_list(pyperclip.paste())
                say(f"Loaded the upload list ({n} items). The AI can read it now.")
            except ValueError as e:
                say(str(e) if str(e).startswith("That") else "The clipboard doesn't hold the plugin's upload list. In Studio click 'Copy list for the helper', press Ctrl+C, then type list.")
        elif cmd == "key":
            show_connection(host, s["port"], s["key"])
        elif cmd == "newkey":
            key = netconfig.new_key(SETTINGS, s)
            say("New key made. Restarting the connection...")
            httpd.shutdown()
            httpd = serve(ctl, key, host, int(s["port"]))
            threading.Thread(target=httpd.serve_forever, daemon=True).start()
            show_connection(host, s["port"], key)
        elif cmd == "zones clear":
            ctl.clear_zones()
            say("All no-click zones removed.")
        elif cmd == "pause":
            ctl.set_paused(True)
        elif cmd == "resume":
            ctl.set_paused(False)
        elif cmd in ("quit", "exit", "stop"):
            say("Stopping.")
            os._exit(0)
        elif cmd:
            print("Commands: list, key, newkey, zones clear, pause, resume, quit")


if __name__ == "__main__":
    main()
