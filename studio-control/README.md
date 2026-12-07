# Secret Co Studio Control (lets Grok Bot use Studio on this PC)

A small program on Noah's Windows PC. It lets an AI (Grok Bot) **see Roblox Studio and click/type
in it** over a private Tailscale connection, so it can fill in Save to Roblox for each item.

**What the AI can't do in Normal mode (the default), whatever it's told:**
- see or touch any app except Roblox Studio
- click Submit, Upload, Buy, Pay, Confirm, Publish, OK, Save, Delete, or anything about Robux, prices or sales
- press Enter, Space or Delete
- do anything while a purchase or payment window is open (it locks until you resume)

**In Normal mode you always click Submit and pay the fee yourself.** Full Access (below) changes
that, only when you turn it on.

## Install (once)

1. **Python 3.11+** from python.org/downloads/windows. Tick **"Add python.exe to PATH"**.
2. **Tailscale** from tailscale.com/download. Sign in. This is the private network; the PC is
   never open to the internet.
3. Put this `studio-control` folder somewhere permanent and double-click **install.bat**.
4. In **Grok Bot**, add the **Tailscale** plugin and connect it to the **same** Tailscale account,
   so Grok Bot's computer can reach this PC.

## Each session

1. Open Studio and run the plugin's **Make everything**.
2. Double-click **run.bat**. The control window shows the **Address** and **Key**, and lists
   every action the AI takes.
3. In the plugin click **Copy list for the helper**, press **Ctrl+C**, then click **Load upload
   list**. The AI can now read the titles and descriptions.
4. The first time only, paste the prompt from **GROK_BOT_PROMPT.md** into Grok Bot, with the
   Address and Key filled in.
5. Watch the first few items. When Grok Bot says an item is ready, check it and click
   **Submit** yourself.

## The control window

- **Green banner = NORMAL.** Grok Bot fills the form, and **you** click Submit.
- **Big red STOP button:** ends Full Access and pauses everything instantly.
- **Pause / Resume.** Resume also unlocks after a payment window was seen.
- **Load upload list:** after **Copy list for the helper** in the plugin.
- **Address / Key** with Copy buttons, and **Make a new key** (the old one stops working).
- **Live log** of everything Grok Bot does.

| Hotkey | |
|---|---|
| **Ctrl+Alt+X** | **KILL**: closes Studio Control instantly. Full Access ends with it. |
| **Ctrl+Alt+P** | pause/resume |
| **Ctrl+Alt+B** | hover over a button (e.g. **Submit**) and press this: no-click zone in Normal mode |

## Full Access (hands-off uploads, spends Robux)

Off every time Studio Control starts. **Only you can turn it on, from this window.** Grok Bot has
no way to turn it on.

1. Click **Turn on Full Access…**, read the warning, and pick a time limit: 15 minutes,
   **1 hour** (default) or until you turn it off.
2. Optionally set a budget: **max uploads** and/or **max Robux in fees**.
3. Type **FULL ACCESS**. The banner turns **red** and shows the time left and budget used.

While it's on, Grok Bot can click Submit, OK and Confirm, press Enter, and pay upload fees.
- **Still blocked:** prices and sales, buying Robux or Premium (those screens also lock it), and
  deleting anything. To allow one, change it to `false` under `full_access_hard_blocks` in
  `control_settings.json`. Windows keys and leaving Studio are blocked always.
- **Budget:** each Submit/Pay/Confirm click starts an upload, and clicks within 90 seconds count
  as the same one. The fee is read from Studio's window; if it can't be read, it counts
  **750 Robux** (`assumed_upload_fee_robux`). It refuses an upload that would go over the budget,
  and returns to Normal once the budget is used.
- **It ends** when the time is up, the budget is used, you click STOP or Turn OFF, a real-money
  screen appears, or Studio Control restarts.
- **Log:** every Full Access action is written to `full_access_log.jsonl` (time, action, window,
  button clicked, Robux counted), with a small screenshot in `full_access_shots/`.

## Good to know

- **Who can control Studio:** anyone with **both** the key **and** access to your Tailscale
  network. Never post the key anywhere. Turn it off (Ctrl+Alt+X) when you're not using it.
- **Studio only:** it brings the Studio window to the front before every click or keypress,
  and refuses to click where another app is on top. Screenshots capture just that window's
  contents, even if something covers it.
- **Long dropdowns** are picked by name through Windows. If that fails, it reads the list on
  screen using Windows OCR (installed by install.bat when possible).
- **Settings:** `control_settings.json` holds the port, hotkeys, key and the blocked words.
  `control.log` records everything the AI did. `test.bat` runs the self-tests.
