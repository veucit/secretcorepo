# Secret Co Upload Helper (Windows)

Fills Roblox Studio's **Save to Roblox** form for each item: title, description, item type
(Hair) and creator (**Secret Co**, group 14116203). By default it **stops before Submit** and says
"Review and click Submit". It never confirms a payment, never sets a price, never puts anything on
sale, and only clicks inside the Save to Roblox window.

## Install (once)

1. Install **Python 3.11 or newer** from python.org/downloads/windows. On the first setup screen
   tick **"Add python.exe to PATH"**.
2. Put this `helper` folder somewhere permanent (e.g. `Documents\SecretCoHelper`).
3. Double-click **install.bat**. It downloads what the helper needs (a few minutes).

Run Studio normally (**not** "as administrator"), or the hotkeys can't reach it.

## Each upload session

1. In Studio, open the plugin and click **Make everything** (or prepare items in Advanced tools).
2. Click **Copy list for the helper** (Easy screen step 7, or Validate & Upload tab) and press
   **Ctrl+C**.
3. Double-click **run.bat**. In the helper window click **Load list (from clipboard)**.
4. In Studio: **Get next item ready**, then right-click the selected item in the Explorer >
   **Save to Roblox**.
5. Press **Ctrl+Alt+F** (or **Fill now**). The helper fills the form and says
   **Review and click Submit**. Check it and click Submit yourself (pay the fee as usual).
6. Open the next item's Save to Roblox window and press **Ctrl+Alt+N** (Uploaded - next item).
   That marks the last one done and fills the new window. Repeat.

The helper works out which item a window is for from the title Studio pre-fills. If it can't
tell, it uses the next item in its list and warns you to double-check.

## Calibrate (once, and again if Studio's layout changes)

Click **Calibrate** with Studio's Save to Roblox window open. The helper asks you to **hover** (not
click) over each part and press **Ctrl+Alt+C**:

- the window's top-left corner, then its bottom-right corner
- the title box, the description box
- the item type dropdown, then (opening it yourself) the **Hair** choice
- the creator dropdown, then (opening it yourself) the **Secret Co** choice
- the Submit button (hover only)

It saves `calibration.json` and a small `anchor.png` screenshot. It finds the window through
Windows when it can, and by that screenshot when it can't. If you change display scaling, move to
another monitor, or Studio updates the form, calibrate again.

## Safety

- **STOP: Ctrl+Alt+X** ends the helper instantly. So does slamming the mouse into a screen corner.
- **Auto-submit** is off every time you start. Ticking it asks you to type **SUBMIT**. It then clicks
  Submit for you, but only when the window's title matches an item in the list, and never for an
  item already marked done. It still stops at any payment or fee confirmation, moderation message,
  error or new pop-up, and tells you what it saw. Uploads cost Robux, so leave it off unless
  you're sure.
- It stops and explains if the window isn't open, Studio isn't in front, a box doesn't take the
  text, or a calibrated spot falls outside the window.
- Prices are shown in the list for reference only. Set prices and sales in Creator Hub yourself.

## Files

`helper_settings.json` holds hotkeys, timeouts and window titles (edit with Notepad).
`calibration.json` and `anchor.png` hold the calibration. `progress.json` records which items are
done; delete it to start over. `helper.log` is the log to send if something goes wrong.
`test.bat` runs the helper's self-tests.
