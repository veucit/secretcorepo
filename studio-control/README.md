# Secret Co Studio Control (lets an AI use Studio on this PC)

A small program on Noah's Windows PC. It lets an AI **see Roblox Studio and click/type in it**, so
it can fill in Save to Roblox for each item. The AI is **Claude Code on the same PC** (recommended,
no Tailscale needed), or Grok Bot on another computer over a private Tailscale connection.

**What the AI can't do in Normal mode (the default), whatever it's told:**
- see or touch any app except Roblox Studio
- click Submit, Upload, Buy, Pay, Confirm, Publish, OK, Save, Delete, or anything about Robux, prices or sales
- press Enter, Space or Delete
- do anything while a purchase or payment window is open (it locks until you resume)

**In Normal mode you always click Submit and pay the fee yourself.** Full Access (below) changes
that, only when you turn it on.

## Claude Code on this PC (recommended)

1. Download **SecretCoStudioControl.exe** from the repo's **Releases** page and run it. It installs
   the Studio plugin by itself.
2. Click **Set up / update Claude Code folder**. It makes `%USERPROFILE%\SecretCo AI` with:
   - `studioctl.exe`: the one command Claude Code uses;
   - `studioctl.json`: this PC's address (127.0.0.1) and key;
   - `CLAUDE.md`: the instructions and hard rules;
   - `.claude\settings.json`: lets Claude Code run `studioctl.exe` without asking each time, and
     stops it touching Studio Control's settings or calling it any other way.
3. In Studio, run the plugin's **Make everything** and tick **AI helper mode** (Easy mode, step 7).
   The first time, Studio may ask whether the plugin may use **localhost**; click **Allow**.
4. Open Claude Code in that folder (Claude desktop app → Code → pick the folder, or in a terminal
   `cd "%USERPROFILE%\SecretCo AI"` then `claude`). Say **start**.

Each new exe refreshes `studioctl.exe` and `CLAUDE.md` in that folder when it starts. Keep Claude
Code's normal permission mode, so it asks before anything other than `studioctl.exe`.

**Claude Code can't turn on Full Access.** Studio Control refuses every click, key or typing aimed
at its own window, even in whole-computer Full Access, and Full Access can't be switched on over
the connection at all. Only you can, by typing FULL ACCESS in that window.

## Easiest: the one exe

Download **SecretCoStudioControl.exe** from the repo's **Releases** page and run it. That's all:
- it installs/updates the Studio plugin by itself (into Studio's Plugins folder);
- **Copy Grok Bot prompt** copies the prompt with your address and key already filled in;
- Grok Bot's studioctl updates itself from your PC, so it never needs downloading again;
- your key and settings live in `%LOCALAPPDATA%\SecretCoStudioControl`, so a newer exe keeps them.

For a new version, click **Get the newest version**, download the exe, close the old one and run
the new one. You still need **Tailscale** (below). Python is only needed to run from source.

## Install from source (instead of the exe)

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
3. In the plugin (Easy mode, step 7) tick **AI helper mode**. The control window says
   **plugin connected**. Grok Bot can now read every item (title, description, Ready / Needs fix)
   as text and ask the plugin to clean and select an item. The first time, Studio may ask whether
   the plugin may use **localhost**; click **Allow**. Everything stays on this PC.
   (Without AI helper mode: click **Copy list for the helper**, press **Ctrl+C**, then click
   **Load upload list**.)
4. The first time only, paste the prompt from **GROK_BOT_PROMPT.md** into Grok Bot, with the
   Address and Key filled in.
5. Click **Open** next to the live view link to watch your screen in a browser while Grok Bot works, with a STOP
   button. When Grok Bot says an item is ready, check it and click **Submit** yourself.

## The control window

- **Green banner = NORMAL.** Grok Bot fills the form, and **you** click Submit.
- **Big red STOP button:** ends Full Access and pauses everything instantly.
- **Pause / Resume.** Resume also unlocks after a payment window was seen.
- **Load upload list:** after **Copy list for the helper** in the plugin.
- **Address / Key** with Copy buttons, and **Make a new key** (the old one stops working).
- **Live view:** a link that shows your screen, updating a few times a second, with the status
  and a STOP button. It works on your phone too if it's on your Tailscale. It has its own view-only
  key: it can't control anything except STOP. **The link is for you only**; don't give it to Grok Bot.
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
`fill-item --submit` does a whole upload in one go: fill, Submit, confirm the fee, wait for
success, then mark the item uploaded.

**Whole computer** (ticked by default in the dialog): Grok Bot can see and click **any app and the
whole screen**, not just Studio, and press Windows keys and Alt+Tab. **Close anything private
first** (banking, email, messages, password manager), because it can see whatever is on screen.
Untick it to keep Grok Bot inside Studio. Ctrl+Alt+Delete and the hard blocks below stay blocked
either way.
- **Still blocked:** prices and sales, buying Robux or Premium (those screens also lock it), and
  deleting anything. To allow one, change it to `false` under `full_access_hard_blocks` in
  `control_settings.json`. Without "whole computer", Windows keys and leaving Studio stay blocked.
- **Budget:** each Submit/Pay/Confirm click starts an upload, and clicks within 90 seconds count
  as the same one. The fee is read from Studio's window; if it can't be read, it counts
  **750 Robux** (`assumed_upload_fee_robux`). It refuses an upload that would go over the budget,
  and returns to Normal once the budget is used.
- **It ends** when the time is up, the budget is used, you click STOP or Turn OFF, a real-money
  screen appears, or Studio Control restarts.
- **Log:** every Full Access action is written to `full_access_log.jsonl` (time, action, window,
  button clicked, Robux counted), with a small screenshot in `full_access_shots/`.

## Using less of Grok Bot's usage

- `items` and `text` return **text**, which costs far less than looking at pictures.
- `fill-item "Title"` does the whole form in **one** command, with no screenshots.
- `wait` waits for the screen to change or for some text to appear, without the AI looking again
  and again.
- Screenshots are small JPEGs (1000 px wide; `screenshot_max_width` in `control_settings.json`).

## Good to know

- **Who can control Studio:** anyone with **both** the key **and** access to your Tailscale
  network. Never post the key anywhere. Turn it off (Ctrl+Alt+X) when you're not using it.
- **Studio only (Normal mode):** it brings the Studio window to the front before every click or keypress,
  and refuses to click where another app is on top. Screenshots capture just that window's
  contents, even if something covers it.
- **Long dropdowns** are picked by name through Windows. If that fails, it reads the list on
  screen using Windows OCR (installed by install.bat when possible).
- **If fill-item stops:** its message names the step, e.g. "Stopped at step 3/6 open Save to
  Roblox: ... no new window opened ...", and lists Studio's windows. Opening is retried once, and
  it never types into the main Studio window.
- **If fill-item can't find a box:** Studio's window may use other words. Run `studioctl text`
  to see its labels, and put them in `fill_recipe` in `control_settings.json` (the defaults are in
  `studiocontrol/fillitem.py`).
- **Settings:** `control_settings.json` holds the port, hotkeys, key and the blocked words.
  `control.log` records everything the AI did. `test.bat` runs the self-tests.
