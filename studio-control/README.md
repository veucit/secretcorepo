# Secret Co Studio Control (lets Grok Bot use Studio on this PC)

A small program on Noah's Windows PC. It lets an AI (Grok Bot) **see Roblox Studio and click/type
in it** over a private Tailscale connection, so it can fill in Save to Roblox for each item.

**What the AI can't do, whatever it's told:**
- see or touch any app except Roblox Studio
- click Submit, Upload, Buy, Pay, Confirm, Publish, OK, Save, Delete, or anything about Robux, prices or sales
- press Enter, Space or Delete
- do anything while a purchase or payment window is open (it locks until you resume)

**You always click Submit and pay the fee yourself.**

## Install (once)

1. **Python 3.11+** from python.org/downloads/windows. Tick **"Add python.exe to PATH"**.
2. **Tailscale** from tailscale.com/download. Sign in. This is the private network; the PC is
   never open to the internet.
3. Put this `studio-control` folder somewhere permanent and double-click **install.bat**.
4. In **Grok Bot**, add the **Tailscale** plugin and connect it to the **same** Tailscale account,
   so Grok Bot's computer can reach this PC.

## Each session

1. Open Studio and run the plugin's **Make everything**.
2. Double-click **run.bat**. A black window opens and shows the **Address** and **Key**. Every
   action the AI takes is listed in this window.
3. In the plugin click **Copy list for the helper**, press **Ctrl+C**, then type `list` in the black
   window and press Enter. The AI can now read the titles and descriptions.
4. The first time only, paste the prompt from **GROK_BOT_PROMPT.md** into Grok Bot, with the
   Address and Key filled in.
5. Watch the first few items. When Grok Bot says an item is ready, check it and click
   **Submit** yourself.

## Controls

| | |
|---|---|
| **Ctrl+Alt+X** | **STOP**: turns it off instantly. Closing the black window does the same. |
| **Ctrl+Alt+P** | pause/resume. Also unlocks after a payment window. |
| **Ctrl+Alt+B** | hover over a button (e.g. **Submit**) and press this: the AI can never click there. Do this once for Submit, in case Windows can't tell what that button is. |
| typed `newkey` | makes a new key; the old one stops working. Give Grok Bot the new one. |
| typed `zones clear` | removes the no-click zones |

Slamming the mouse into a screen corner also stops a click in progress.

## Good to know

- **Who can control Studio:** anyone with **both** the key **and** access to your Tailscale
  network. Never post the key anywhere. Turn it off (Ctrl+Alt+X) when you're not using it.
- **Keep Studio visible:** it refuses to click where another app covers Studio.
- **Studio only:** screenshots show only Studio's windows, but anything on top of Studio
  (a chat pop-up) is captured too.
- **Settings:** `control_settings.json` holds the port, hotkeys, key and the blocked words.
  `control.log` records everything the AI did. `test.bat` runs the self-tests.
