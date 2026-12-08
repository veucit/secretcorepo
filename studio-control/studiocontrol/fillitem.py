"""fill-item: does one item's whole Save to Roblox form on Noah's PC, without the AI looking.

  1. (plugin's AI helper mode on) the plugin cleans + checks the item and selects it in Studio
  2. right-click the selected item in the Explorer > "Save to Roblox..."
  3. wait for a NEW Save to Roblox window (never the main Studio window) and check it has the
     Title box; if not, retry once and then say exactly which part failed
  4. fill title + description, pick type / category / creator (by name, via Windows UI Automation)
  5. read every field back to check it
  6. Normal mode: stop - Noah checks and clicks Submit.
     Full Access + submit=True: click Submit, confirm the fee (counted against the budget),
     wait for success or an error, then mark the item uploaded.

Every click and key still goes through Controller's safety checks. The field labels and button
names live in DEFAULT_RECIPE and can be changed in control_settings.json ("fill_recipe") if
Studio's window uses other words.
"""

import re
import time

DEFAULT_RECIPE = {
    # Only the upload window's own titles: "publish"/"create" would also match Studio's Publish-a-place window.
    "dialog_titles": ["save to roblox", "asset configuration", "asset config"],
    "menu_item": ["Save to Roblox"],
    # newer Studio puts it in a submenu
    "submenu_item": ["Save / Export", "Save/Export", "Save & Export", "Save and Export"],
    # In Roblox's order (create.roblox.com > Upload and publish): Content Type / Submit As first, then the
    # asset type (that starts Roblox's validation), and only after validation Title, Description, Creator.
    "fields": [
        {"choose": ["Content Type", "Submit As"], "option": ["Avatar Item", "Avatar Asset"], "optional": True, "radio": True},
        {"choose": ["Asset Type", "Asset Category", "Category", "Accessory Type", "Subcategory", "Item Type", "Avatar Item Type"],
         "option": ["{category}", "{category} Accessory", "{category} Accessories"]},
        {"wait": "validation"},
        {"set": ["Title", "Name"], "value": "{title}"},
        {"set": ["Description"], "value": "{description}"},
        {"choose": ["Creator", "Owner", "Group", "Publish As", "Upload As"], "option": "{creator}", "exact": True},
    ],
    # Any of these means "this is the upload form" (the Title box only appears after validation).
    "form_markers": {"edit": ["Title"], "combo": ["Content Type", "Submit As", "Asset Type", "Asset Category"]},
    "validation_ok_text": ["validation succeeded", "validation successful", "validation passed", "passed validation"],
    "validation_timeout_s": 90,
    "submit": ["Submit", "Save", "Upload", "Create"],
    "confirm": ["Confirm", "Buy", "Pay", "Purchase", "Submit", "OK", "Yes"],
    "success_text": ["success", "successfully", "uploaded", "submitted", "in review", "has been created", "has been saved"],
    # Always a problem, wherever it shows:
    "error_text": ["error", "failed", "not part of the approved", "rejected", "insufficient", "could not", "couldn't"],
    # Only a problem when it appears after we start (the form's own hints say "must not exceed..." etc.):
    "error_text_new": ["invalid", "exceed", "too many", "too long", "moderat", "not allowed"],
    "dialog_timeout_s": 30,  # Studio's upload window can take a while to load the first time
    "form_timeout_s": 10,  # after it appears, how long to wait for its Title box
    "open_attempts": 2,
    "result_timeout_s": 60,
}

# The steps fill-item goes through, in order. A stop names one of these.
STEPS = {
    "item": "1/6 find the item",
    "prep": "2/6 plugin prep",
    "open": "3/6 open Save to Roblox",
    "fill": "4/6 fill the form",
    "check": "5/6 check the form",
    "submit": "6/6 submit",
}


class FillError(Exception):
    def __init__(self, stage, message, detail=None, **extra):
        super().__init__(message)
        self.stage = stage
        self.detail = detail
        self.extra = extra


EXACT_FIELDS = ("creator", "owner", "group", "publish as", "upload as")


def _recipe(ctl):
    r = dict(DEFAULT_RECIPE)
    r.update(ctl.fill_recipe or {})
    # who it's published as must match exactly (look-alike groups), whatever a saved recipe says
    r["fields"] = [dict(f, exact=True) if any(_norm(n).lower() in EXACT_FIELDS for n in f.get("choose", [])) else f
                   for f in r["fields"]]
    return r


def _fmt(value, item):
    out = value
    for k in ("title", "description", "category", "creator"):
        out = out.replace("{" + k + "}", str(item.get(k) or ""))
    return out


def _norm(t):
    return " ".join((t or "").replace("\r\n", "\n").split())


def _find_item(ctl, title):
    b = ctl.bridge
    if b and b.connected():
        hits = b.find_all(title)
        if len(hits) > 1:
            ids = ", ".join(f"{h.get('id')} ({' > '.join(h.get('path') or [])})" for h in hits)
            raise FillError("item", f"{len(hits)} items are called \"{title}\". Run fill-item with the id instead: {ids}.",
                            detail="duplicate_title")
        if hits:
            return hits[0], True
    try:
        for it in ctl.upload_list()["items"]:
            if _norm(it.get("title")).lower() == _norm(title).lower():
                return it, False
    except Exception:  # noqa: BLE001 - Refused when no list is loaded
        pass
    raise FillError("item", f"\"{title}\" isn't in the plugin's items or the upload list. Run `studioctl items`.")


def _is_main(w):
    t = (w.get("title") or "").strip().lower()
    return t == "roblox studio" or t.endswith("- roblox studio")


def _main(ctl):
    wins = ctl.d.studio_windows()
    named = [w for w in wins if _is_main(w)]
    pool = named or wins
    if not pool:
        return None
    return max(pool, key=lambda w: (w["rect"][2] - w["rect"][0]) * (w["rect"][3] - w["rect"][1]))


def _not_form_windows(ctl):
    """Studio's main window(s): never the Save to Roblox form, whatever the place is called."""
    m = _main(ctl)
    ids = {w["id"] for w in ctl.d.studio_windows() if _is_main(w)}
    if m:
        ids.add(m["id"])
    return ids


def _dialog(ctl, r, skip_ids):
    """A Save to Roblox window that isn't one of skip_ids (by title)."""
    for w in ctl.d.studio_windows():
        t = (w["title"] or "").lower()
        if w["id"] in skip_ids or _is_main(w):
            continue
        if any(k in t for k in r["dialog_titles"]):
            return w
    return None


def _first_field(r):
    for f in r["fields"]:
        if "set" in f:
            return f["set"]
    return ["Title"]


def _is_form(ctl, r, w):
    m = r.get("form_markers") or {"edit": _first_field(r)}
    for kind, labels in m.items():
        if labels and ctl.d.find_control(w["id"], kind, labels) is not None:
            return True
    return False


def _titles(ctl):
    return [w["title"] or "(no title)" for w in ctl.d.studio_windows()]


def _rank_rows(rows, path):
    """Rows whose parents match the item's Explorer path first, then the most indented (deepest)."""
    parents = [p.lower() for p in (path or [])[:-1]]

    def score(row):
        anc = [a.lower() for a in row.get("ancestors") or []]
        n = 0
        while n < min(len(anc), len(parents)) and anc[-1 - n] == parents[-1 - n]:
            n += 1
        return (n, row["rect"][0])
    return sorted(rows, key=score, reverse=True)


def _pick_row(ctl, item, note):
    """The Explorer row for exactly this item. Returns (rect, None) or (None, (detail, message))."""
    b = ctl.bridge
    if not (b and b.connected() and item.get("id")):
        row = ctl.d.explorer_selected()
        if row:
            return row, None
        rows = ctl.d.explorer_rows(item["title"]) if hasattr(ctl.d, "explorer_rows") else []
        if len(rows) == 1:
            return rows[0]["rect"], None
        return None, ("no_selection", "nothing is selected in Studio's Explorer (turn on the plugin's AI helper mode, or select the item)")

    rows = ctl.d.explorer_rows(item["title"]) if hasattr(ctl.d, "explorer_rows") else []
    how = "Explorer row"
    if not rows:
        sel = ctl.d.explorer_selected()  # Windows sees a highlighted row in the Explorer pane
        if sel and b.command("is_selected", item["title"], item=item["id"]).get("ok"):
            return sel, None
        # Studio's newer Explorer doesn't show its rows to Windows: read them off the screen
        rows = _screen_rows(ctl, item, note)
        how = "Explorer row (read off the screen)"
        if rows is None:
            return None, ("no_row", "Windows can't see Studio's Explorer rows and can't read the screen here "
                                    "(Windows text recognition isn't available), so I can't find the item's row")
    if not rows:
        return None, ("no_row", f"I can't see a row called \"{item['title']}\" in the Explorer pane "
                                "(is the Explorer open, and the item scrolled into view?)")
    # Click each same-named Explorer row (e.g. the item's folder and the Accessory) until the plugin
    # confirms Studio has exactly this Accessory selected. The selection is cleared first, so a click
    # that lands somewhere else (like the Properties panel) can't look like a match.
    main = _main(ctl)
    seen = []
    for cand in _rank_rows(rows, item.get("path")):
        rr = cand["rect"]
        b.command("deselect", item["title"], item=item["id"])
        from .server import Refused  # here, not at the top: server imports this module
        try:
            ctl._bring_front(main)
            ctl._click_screen((rr[0] + rr[2]) // 2, (rr[1] + rr[3]) // 2, "left", False, main)
        except Refused as e:  # e.g. something else covers that spot: try the next row
            seen.append(f"y={(rr[1] + rr[3]) // 2}: not clicked ({e})")
            continue
        ctl.sleep(0.3)
        res = b.command("is_selected", item["title"], item=item["id"])
        if res.get("ok"):
            note(f"selected the right {how} (x={(rr[0] + rr[2]) // 2}, y={(rr[1] + rr[3]) // 2}, checked with the plugin)")
            return rr, None
        seen.append(f"y={(rr[1] + rr[3]) // 2}: {res.get('message')}")
    # put the plugin's selection back for next time
    b.command("select", item["title"], item=item["id"])
    return None, ("wrong_selection", f"I clicked each of the {len(rows)} Explorer rows called \"{item['title']}\" but none "
                                     "selected the Accessory itself (" + "; ".join(seen) + ")")


TEXT_MENU_WORDS = ("undo", "redo", "cut", "copy", "paste", "select all")


def _is_text_menu(offered):
    """The menu of a text box (Undo / Cut / Copy / Paste...), not the Explorer's instance menu.
    Seen when the right-click lands on the row while Studio is renaming it."""
    names = [_norm(n) for n in offered or []]
    hits = sum(1 for n in names if any(n.startswith(w) for w in TEXT_MENU_WORDS))
    return hits >= 3 and not any("save to roblox" in n for n in names)


def _escape(ctl, main):
    """Press Escape in Studio only. Never into another app (it could be the AI's own terminal)."""
    try:
        if main is not None:
            ctl._bring_front(main)
    except Exception:  # noqa: BLE001 - Studio couldn't come to the front: then don't press anything
        return False
    if not ctl.d.studio_in_front():
        return False
    ctl.d.press("escape")
    ctl.sleep(0.3)
    return True


def _editing_at(ctl, x, y):
    """A text box under the point: the row is being renamed (or a box covers it)."""
    chain = ctl.d.element_chain(x, y) or []
    return any(ct in ("Edit", "Document") for _, ct in chain[:2])


def _leave_rename(ctl, main, x, y, note):
    """Escape cancels a rename without changing the name (Enter would keep it, so never Enter)."""
    for _ in range(2):
        if not _editing_at(ctl, x, y):
            return True
        if not _escape(ctl, main):
            return False
        note("closed a rename box on the Explorer row (Escape - the name isn't changed)")
    return not _editing_at(ctl, x, y)


def _popup_item(ctl, labels, before):
    """An item starting with one of `labels` in a window that opened after `before` (the menu and
    its submenu are their own windows). Read the way `studioctl text --window` reads a window."""
    want = [lb.lower() for lb in labels]
    if before is None or not hasattr(ctl.d, "window_elements"):
        return None
    for w in _new_popups(ctl, before):
        for e in ctl.d.window_elements(w["id"]) or []:
            name = (e.get("name") or "").strip().lower()
            rect = e.get("rect")
            if rect and rect[2] > rect[0] and any(name.startswith(x) for x in want):
                return rect
    return None


def _find_item_in_menus(ctl, labels, before):
    return ctl.d.find_menu_item(labels) or _popup_item(ctl, labels, before)


def _wait_menu(ctl, r, secs, before=None, labels=None):
    menu, t = None, _Timer(ctl)
    while menu is None and t.elapsed() < secs:
        t.sleep(0.4)
        menu = _find_item_in_menus(ctl, labels or r["menu_item"], before)
    return menu


def _new_popups(ctl, before):
    return [w for w in ctl.d.studio_windows() if w["id"] not in before and not _is_main(w)]


def _close_popups(ctl, main, before, rounds=5):
    """Escape down the menu chain until no window opened after `before` is left (Escape only ever
    goes to Studio). Some close by themselves a moment later, so look again after each press."""
    for _ in range(rounds):
        if not _new_popups(ctl, before):
            return True
        if not _escape(ctl, main):
            return False
        ctl.sleep(0.3)
    return not _new_popups(ctl, before)


def _menu_with_submenu(ctl, r, main, note, how, before=None):
    """After the menu opened: "Save to Roblox" itself, or inside the "Save / Export" submenu
    (newer Studio). Returns its rect or None."""
    # wait for either: the item itself, or the submenu that holds it
    labels = list(r["menu_item"]) + list(r.get("submenu_item") or [])
    _wait_menu(ctl, r, 3.0, before, labels)
    menu = _find_item_in_menus(ctl, r["menu_item"], before)
    if menu:
        note(f"the menu ({how}) has \"Save to Roblox\"")
        return menu
    sub = _find_item_in_menus(ctl, r.get("submenu_item") or [], before)
    if not sub:
        return None
    note(f"the menu ({how}) has a \"Save / Export\" submenu: opening it")
    before_sub = {w["id"] for w in ctl.d.studio_windows()}
    ctl._click_screen((sub[0] + sub[2]) // 2, (sub[1] + sub[3]) // 2, "left", False, main)
    menu = _wait_menu(ctl, r, 1.5, before)
    if not menu:  # Windows can't read this submenu's items at all: read it off the screen
        menu = _ocr_submenu(ctl, r, before_sub, note)
    if not menu and ctl.d.studio_in_front():
        ctl.d.press("right")  # keyboard: open the highlighted submenu, then read it again
        menu = _wait_menu(ctl, r, 1.0, before) or _ocr_submenu(ctl, r, before_sub, note)
    if menu:
        note("the \"Save / Export\" submenu has \"Save to Roblox\"")
    return menu


def _ocr_submenu(ctl, r, before, note, secs=2.5):
    """The "Save to Roblox..." line in a submenu window that opened after `before`, read off the
    screen. Only a line that reads "Save to Roblox" counts (never "Save to File...")."""
    if not hasattr(ctl.d, "ocr"):
        return None
    want = [_ocr_key(x) for x in r["menu_item"]]
    t = _Timer(ctl)
    read = []
    while True:
        pops = _new_popups(ctl, before)
        # the menu itself, not its empty shadow window: titled first, then the smallest
        pops.sort(key=lambda w: (not (w.get("title") or "").strip(),
                                 (w["rect"][2] - w["rect"][0]) * (w["rect"][3] - w["rect"][1])))
        for w in pops:
            lines = ctl.d.ocr(w["rect"])
            if lines is None:
                note("can't read the submenu: Windows text recognition isn't available")
                return None
            read += [text for text, _ in lines]
            for text, rect in lines:
                k = _ocr_key(text).rstrip(".…")
                if any(k.startswith(x) for x in want) and "file" not in k:
                    return [w["rect"][0] + 4, rect[1], w["rect"][2] - 4, rect[3]]
        if t.elapsed() >= secs:
            break
        t.sleep(0.5)
    if read:
        note("read the submenu off the screen: " + ", ".join(dict.fromkeys(read)))
    return None


def _open_menu(ctl, r, item, row, main, note):
    """Open the Explorer menu for the item. Returns (menu item rect, None) or (None, (detail, message)).

    Studio renames an Explorer row when a row that is ALREADY selected is pressed again, and then a
    right-click there gets the text box's menu (Undo, Cut, Copy, Paste...). So:
      1. the plugin clears the selection, then the row is right-clicked: a right-click on a row that
         isn't selected selects it and shows its menu, without renaming;
      2. if that still shows the wrong menu: Escape (closes it and cancels the rename, the name is
         kept), then the keyboard's menu key, which opens the menu for the selected row with no click.
    """
    cx, cy = (row[0] + row[2]) // 2, (row[1] + row[3]) // 2
    b = ctl.bridge
    can_deselect = bool(b and b.connected() and item.get("id"))
    # 1. right-click the row as it is (the plugin just confirmed it's the selected item), like a
    #    person does; 2. the same after clearing the selection; 3. the keyboard's menu key
    methods = ["right-click (selection cleared)", "right-click", "menu key"] if can_deselect else ["menu key", "right-click"]
    tried = []
    for how in methods:
        ctl._bring_front(main)
        ctl.sleep(0.6)  # past the double-click time, so this isn't joined with the last click
        if not _leave_rename(ctl, main, cx, cy, note):
            tried.append(f"{how}: skipped, the row still shows a text box after Escape")
            continue
        before_menu = {w["id"] for w in ctl.d.studio_windows()}
        if how.startswith("right-click"):
            if "cleared" in how:
                b.command("deselect", item["title"], item=item["id"])
                ctl.sleep(0.3)
            ctl._click_screen(cx, cy, "right", False, main)
        else:
            if can_deselect:  # the row must be the selected one (the right-click above selects it)
                b.command("select", item["title"], item=item["id"])
                ctl.sleep(0.3)
            # checked right before the key (the plugin call above can take seconds): keys go to the
            # window in front, which must be Studio's main window
            try:
                ctl._bring_front(main)
            except Exception:  # noqa: BLE001
                pass
            if not ctl.d.studio_in_front() or ctl.d.foreground_id() != main["id"]:
                tried.append(f"{how}: skipped, Studio's main window isn't in front")
                continue
            ctl.d.press("apps")
        menu = _menu_with_submenu(ctl, r, main, note, how, before_menu)
        if menu:
            return menu, None
        offered = ctl.d.menu_items() if hasattr(ctl.d, "menu_items") else []
        popups = _new_popups(ctl, before_menu)
        if popups and not offered and hasattr(ctl.d, "window_elements"):
            offered = [e.get("name") for p in popups for e in (ctl.d.window_elements(p["id"]) or []) if e.get("name")]
        seen_wins = ", ".join(f"\"{p['title']}\" {p['rect'][2] - p['rect'][0]}x{p['rect'][3] - p['rect'][1]}" for p in popups)
        if offered and not popups:
            _escape(ctl, main)  # a menu Windows lists but whose window we can't tell apart
        _close_popups(ctl, main, before_menu)
        text_menu = _is_text_menu(offered)
        _leave_rename(ctl, main, cx, cy, note)
        tried.append(f"{how} at x={cx}, y={cy}: "
                     + ("a text box's menu (Studio was renaming the row)" if text_menu else "")
                     + (f" (it offered: {', '.join(offered[:12])})" if offered
                        else "no menu appeared")
                     + (f" [new windows: {seen_wins}]" if popups else ""))
        if can_deselect:
            b.command("select", item["title"], item=item["id"])  # leave the item selected
    return None, ("no_menu_item", "the Explorer menu had no \"Save to Roblox\" item: " + "; ".join(tried))


def _loose(t):
    return "".join(ch for ch in (t or "").lower() if ch.isalnum())


_OCR_SAME = str.maketrans({"0": "o", "1": "i", "l": "i", "|": "i", "!": "i"})


def _ocr_key(t):
    """Lowercase, no spaces, and the letters OCR mixes up made equal (0/O, 1/l/I)."""
    return "".join((t or "").lower().split()).translate(_OCR_SAME)


def _same_text(seen, want):
    """The whole OCR line is the title: OCR may read "(Original)" as "(0riginal)" or add/drop a
    space, but nothing else may be on the line. So the plugin's own list ("3. <title>", "✓ <title>")
    is never taken for an Explorer row."""
    a, b = _ocr_key(seen), _ocr_key(want)
    return bool(a) and a == b


def _overlaps(a, b):
    return a[0] < b[2] and b[0] < a[2] and a[1] < b[3] and b[1] < a[3]


def _screen_rows(ctl, item, note):
    """The item's Explorer rows, read off the screen. None = can't read the screen.

    The plugin selects the item first (Studio scrolls the Explorer to it), then clears the selection,
    so the Properties panel is empty and its Name / Parent rows can't be mistaken for the item.
    Text Windows can name (the Properties rows, the plugin's own boxes) is skipped too, and so is
    text with a "Name" or "Parent" label just left of it. Every row found is still checked by
    clicking it and asking the plugin what got selected.
    """
    main = _main(ctl)
    if main is None or not hasattr(ctl.d, "ocr"):
        return None
    b = ctl.bridge
    b.command("select", item["title"], item=item["id"])
    ctl.sleep(0.8)
    b.command("deselect", item["title"], item=item["id"])
    ctl.sleep(0.6)
    # the screen is read as it looks: Studio must be in front, or this reads (say) Claude Code's
    # window, which shows the title too
    from .server import Refused
    try:
        ctl._bring_front(main)
    except Refused:
        return []
    ctl.sleep(0.4)
    if not ctl.d.studio_in_front():
        note("Studio didn't come to the front, so I can't read its Explorer")
        return []
    lines = ctl.d.ocr(main["rect"])
    if lines is None:
        return None
    known = ctl.d.named_elements(item["title"]) if hasattr(ctl.d, "named_elements") else []
    labels = [rect for text, rect in lines if _loose(text) in ("name", "parent")]
    rows = []
    for text, rect in lines:
        if not _same_text(text, item["title"]):
            continue
        cy = (rect[1] + rect[3]) / 2
        if any(abs(cy - (lb[1] + lb[3]) / 2) <= 8 and lb[2] <= rect[0] + 4 and rect[0] - lb[2] < 400 for lb in labels):
            continue  # "Name  <title>": a Properties row
        if any(_overlaps(rect, k) for k in known):
            continue  # Windows knows this text: it isn't the Explorer's (whose rows Windows can't see)
        top = ctl.d.root_at((rect[0] + rect[2]) // 2, int(cy))
        if not top or top.get("own") or top.get("id") != main["id"]:
            continue  # another window (Studio Control, a pop-up) is on top of that spot
        rows.append({"rect": [rect[0], rect[1] - 2, rect[2], rect[3] + 2], "ancestors": []})
    note(f"read the screen: {len(rows)} row(s) called \"{item['title']}\" outside the Properties panel")
    return rows


def _await_dialog(ctl, r, before, skip, timeout, note, label):
    """Wait for the upload window to open (a NEW window, not Studio's main one) and show its form.
    Returns (window, None) or (None, (detail, message))."""
    dlg, t = None, _Timer(ctl)
    while dlg is None and t.elapsed() < timeout:
        t.sleep(0.25)
        if ctl.paused:
            raise FillError("open", "Noah paused remote control.", detail="paused")
        dlg = _dialog(ctl, r, before | skip)
        if dlg is None:  # a new window with an unexpected title still counts if it has the form
            for w in ctl.d.studio_windows():
                if w["id"] not in before and w["id"] not in skip and not _is_main(w) and _is_form(ctl, r, w):
                    dlg = w
                    break
    if dlg is None:
        return None, ("no_window", f"no upload window opened within {timeout:g} s (Studio's windows: {', '.join(_titles(ctl))})")
    t = _Timer(ctl)
    while not _is_form(ctl, r, dlg) and not _form_on_screen(ctl, dlg) and t.elapsed() < r["form_timeout_s"]:
        t.sleep(0.3)  # Windows can't see into a Studio-drawn form, but its words show on screen
    if _blind(ctl, dlg, r):
        note(f"opened \"{dlg['title']}\" ({label}); Windows can't see inside it, so it's read off the screen")
        return dlg, None
    if not _is_form(ctl, r, dlg):
        return None, ("not_a_form", f"the window \"{dlg['title']}\" opened but has none of its usual boxes (Content Type, Asset Type, Title) "
                                    f"after {r['form_timeout_s']} s (run `studioctl text --window {dlg['id']}` to see its labels)")
    note(f"opened \"{dlg['title']}\" ({label})")
    return dlg, None


def _open_by_plugin(ctl, r, item, note):
    """Fastest and surest: the plugin selects the item and opens Save to Roblox itself
    (plugin:SaveSelectedToRoblox), so no right-click menus are needed. Returns the window or None."""
    b = ctl.bridge
    if not (b and b.connected() and item.get("id")) or r.get("plugin_open") is False:
        return None
    skip = _not_form_windows(ctl)
    before = {w["id"] for w in ctl.d.studio_windows()}
    res = b.command("open_save", item["title"], item=item["id"])
    if not res.get("ok"):
        note(f"the plugin couldn't open Save to Roblox ({res.get('message')}): using the Explorer menu instead")
        return None
    dlg, why = _await_dialog(ctl, r, before, skip, float(r.get("plugin_open_timeout_s", 15)), note, "by the plugin")
    if dlg is None:
        note(f"the plugin asked Studio to open Save to Roblox, but {why[1]}: using the Explorer menu instead")
        m = _main(ctl)
        if m is not None:
            _close_popups(ctl, m, before)
    return dlg


def _open_dialog(ctl, r, item, note):
    """Open Save to Roblox for the selected item and check it really opened. Returns the window."""
    start_ids = {w["id"] for w in ctl.d.studio_windows()}
    skip = _not_form_windows(ctl)
    dlg = _dialog(ctl, r, skip)
    if dlg is not None and _is_form(ctl, r, dlg):
        note(f"using the open \"{dlg['title']}\" window")
        return dlg
    dlg = _open_by_plugin(ctl, r, item, note)
    if dlg is not None:
        return dlg

    attempts = max(1, int(r.get("open_attempts") or 1))
    last = None
    for attempt in range(1, attempts + 1):
        if attempt > 1:
            stale = _dialog(ctl, r, _not_form_windows(ctl))
            if stale is not None:  # the window from the last try is open but was empty: give it more time
                note(f"retrying: waiting again for \"{stale['title']}\" to show its form")
                t = _Timer(ctl)
                while not _is_form(ctl, r, stale) and t.elapsed() < r["form_timeout_s"]:
                    t.sleep(0.5)
                if _is_form(ctl, r, stale):
                    note(f"opened \"{stale['title']}\" (try {attempt})")
                    return stale
                continue
            _escape(ctl, _main(ctl))  # close a stray menu (only ever into Studio)
            ctl.sleep(0.8)
            if ctl.bridge and ctl.bridge.connected():
                ctl.bridge.command("select", item["title"], item=item.get("id"))
            note(f"retrying the open step (try {attempt} of {attempts}) after: {last[1]}")
        if ctl.paused:
            raise FillError("open", "Noah paused remote control.", detail="paused")

        # a) the item's row in the Explorer, checked with the plugin
        row, why = _pick_row(ctl, item, note)
        if not row:
            last = why
            continue

        # b) open the item's menu and find "Save to Roblox..." in it
        main = _main(ctl)
        skip = _not_form_windows(ctl)
        before = {w["id"] for w in ctl.d.studio_windows()}
        menu, why = _open_menu(ctl, r, item, row, main, note)
        if not menu:
            last = why
            continue
        ctl._click_screen((menu[0] + menu[2]) // 2, (menu[1] + menu[3]) // 2, "left", False, main)
        note("clicked \"Save to Roblox...\" in the right-click menu")

        # c) a NEW window must appear (not the main Studio window), d) and be the form
        dlg, why = _await_dialog(ctl, r, before, skip, r["dialog_timeout_s"], note, f"try {attempt}")
        if dlg is None:
            last = why
            continue
        return dlg

    m = _main(ctl)
    if m is not None:
        _close_popups(ctl, m, start_ids)  # never leave a menu open behind a STOPPED
    raise FillError("open", f"Save to Roblox didn't open after {attempts} tries: {last[1]}.", detail=last[0],
                    windows=_titles(ctl))


class _Timer:
    """Counts real time AND the sleeps (tests use a fake sleep), so timeouts are honest on a slow PC."""

    def __init__(self, ctl):
        self.ctl, self.t0, self.slept = ctl, ctl.clock(), 0.0

    def sleep(self, s):
        self.ctl.sleep(s)
        self.slept += s

    def elapsed(self):
        return max(self.slept, self.ctl.clock() - self.t0)


def _texts(ctl, wid, values=False):
    """The window's labels (and, with values=True, what's typed in its boxes)."""
    out = []
    for e in ctl.d.window_elements(wid) or []:
        if e.get("name"):
            out.append(e["name"])
        if values and e.get("value"):
            out.append(e["value"])
    return out


def _new(texts, baseline):
    return [t for t in texts if t not in baseline]


def _problems(r, texts, baseline):
    hits = _matching(texts, r["error_text"])
    hits += [t for t in _matching(_new(texts, baseline), r.get("error_text_new") or []) if t not in hits]
    return hits


def _form_on_screen(ctl, w):
    """The upload form's own words ("Title" and "Description") can be read in that window."""
    if not hasattr(ctl.d, "ocr"):
        return False
    try:
        keys = {_ocr_key(t) for t, _ in (ctl.d.ocr(w["rect"]) or [])}
    except Exception:  # noqa: BLE001
        return False
    return "title" in keys and "description" in keys


def _blind(ctl, w, r=None):
    """True when Windows can't see inside the window (Studio draws it itself)."""
    if r is not None and _is_form(ctl, r, w):
        return False
    els = ctl.d.window_elements(w["id"]) or []
    useful = [e for e in els if e.get("type") in ("Edit", "ComboBox", "Button", "Text", "CheckBox", "Document")]
    return len(useful) < 3


# --- filling a window Windows can't see into, by reading the screen ----------------------------

def _cy(rect):
    return (rect[1] + rect[3]) / 2


def _cx(rect):
    return (rect[0] + rect[2]) / 2


def _is(text, want):
    return _ocr_key(text).rstrip(".…:*") == _ocr_key(want).rstrip(".…:*")


class _Screen:
    """What the upload window (and any list it opened) shows, read off the screen."""

    def __init__(self, ctl, dlg):
        self.ctl, self.dlg = ctl, dlg
        self.base = {w["id"] for w in ctl.d.studio_windows()}

    def read(self):
        lines = list(self.ctl.d.ocr(self.dlg["rect"]) or [])
        for w in _new_popups(self.ctl, self.base):  # a dropdown list may be its own window
            lines += list(self.ctl.d.ocr(w["rect"]) or [])
        return lines

    def label(self, lines, names):
        for name in names:
            for text, rect in lines:
                if _is(text, name):
                    return rect
        return None

    @staticmethod
    def row(lines, lab):
        """Text on the label's row, right of it (the value its box or dropdown shows)."""
        return sorted([(t, rc) for t, rc in lines if abs(_cy(rc) - _cy(lab)) <= 12 and rc[0] > lab[2] - 2],
                      key=lambda x: x[1][0])

    def box_point(self, lab):
        d = self.dlg["rect"]
        x = max(lab[2] + 60, d[0] + int(0.62 * (d[2] - d[0])))
        return int(min(x, d[2] - 40)), int(_cy(lab))


def _fill_by_screen(ctl, r, dlg, item, note, at, submit, steps, stop_at_confirm=False):
    """Fill the upload window by reading it off the screen (Studio draws it itself, so Windows can't
    see its boxes): Content Type, Asset Category (+ Roblox's check), Creator, Title, Description.
    Never touches the fee button or the data-sharing switch; Noah checks the form and clicks."""
    note("Windows can't see inside the upload window: filling it by reading the screen")
    sc = _Screen(ctl, dlg)
    ctl._bring_front(dlg)
    baseline = {_ocr_key(t) for t, _ in sc.read()}
    for f in r["fields"]:
        ctl._guard(wait=True)
        if ctl.paused:
            raise FillError("fill", "Noah paused remote control.", detail="paused")
        if "wait" in f:
            at("check")
            _wait_validation_screen(ctl, r, sc, note, baseline)
            at("fill")
        elif "choose" in f:
            options = f["option"] if isinstance(f["option"], list) else [f["option"]]
            wants = []
            for o in options:
                w = _fmt(o, item).strip()
                if w and w not in wants:
                    wants.append(w)
            for w in wants:
                if ctl.policy.blocked_click([(w, "ListItem")], ctl.mode):
                    raise FillError("fill", f"\"{w}\" isn't something I'm allowed to choose.")
            if f.get("radio"):
                _radio_screen(ctl, sc, f, wants, note)
            else:
                _choose_screen(ctl, sc, f, wants, note)
        elif "set" in f:
            want = _fmt(f["value"], item)
            if not want.strip():
                note(f"no {f['set'][0].lower()} for this item: left as it is")
                continue
            _type_screen(ctl, sc, f, want, note)
    # final check of what the form shows
    lines = sc.read()
    shown = [t for t, _ in lines]
    at("check")
    fields = _read_back(sc, r, item, lines)
    for fr in fields:
        note(f"check {fr['field']}: {'OK' if fr['ok'] else 'NOT OK'} (wants \"{fr['want'][:40]}\", shows \"{fr['shows'][:40]}\")")
    wrong = [fr for fr in fields if not fr["ok"]]
    if wrong:
        raise FillError("check", "After filling, the form doesn't show what it should for: "
                        + ", ".join(fr["field"] for fr in wrong) + ". Noah: check those before uploading.",
                        detail="read_back", fields=fields, dialog=dlg["id"])
    problems = [t for t in shown if any(k in t.lower() for k in r["error_text"]) and _ocr_key(t) not in baseline]
    if problems:
        raise FillError("check", "Roblox's upload window shows a problem.", detail="validation_failed", texts=problems[:10])
    if submit:
        at("submit")
        return _submit_by_screen(ctl, r, sc, item, note, steps, stop_at_confirm)
    msg = (f"\"{item['title']}\" is filled in the upload window (read off the screen). Noah: check Hair, Secret Co, "
           "the title and description, then click the Robux button yourself.")
    note(msg)
    out = {"ok": True, "stage": "filled", "message": msg, "window": dlg["id"], "dialog": dlg["id"], "steps": steps,
           "ocr": _ocr_lines(ctl, dlg), "fields": fields}
    watch_upload(ctl, r, item, dlg["id"])
    return out


_COUNTER = re.compile(r"^\d+\s*/\s*\d+$")
_DOTS = re.compile(r"(\.\.\.|\u2026)\s*$")


def _set_match(shows, want):
    """How well an OCR'd box line matches the text typed into it: (2 = the same, allowing a few
    OCR slips; 1 = the box cuts the text off and what shows is its start; 0 = different), note."""
    import difflib
    got = "".join(ch for ch in _ocr_key(_DOTS.sub("", shows)) if ch.isalnum())
    key = "".join(ch for ch in _ocr_key(want) if ch.isalnum())
    if not got or not key:
        return 0, ""

    def slips(a, b):  # letters that differ; a colour name differing is several, an OCR slip one
        same = sum(m.size for m in difflib.SequenceMatcher(None, a, b, autojunk=False).get_matching_blocks())
        return max(len(a), len(b)) - same
    allowed = 1 + len(key) // 20
    if slips(got, key) <= allowed:
        return 2, "" if got == key else "OCR slips"
    cut = bool(_DOTS.search(shows)) or len(got) <= len(key) - 3  # a cut-off box, not a near miss
    if cut and 8 <= len(got) < len(key) and slips(got, key[:len(got)]) <= 1:
        return 1, f"only the first {len(got)} of {len(key)} letters show"
    return 0, ""


def _read_back(sc, r, item, lines):
    """Read every field back off the finished form: [{field, want, shows, ok}]. Content Type is a
    pair of round buttons OCR can't tell apart: it counts as right when the hair categories (which
    only Avatar Item shows) were there, i.e. when the Asset Type check passed."""
    out = []
    for f in r["fields"]:
        if "choose" in f and not f.get("radio"):
            options = f["option"] if isinstance(f["option"], list) else [f["option"]]
            wants = [w for w in (_fmt(o, item).strip() for o in options) if w]
            lab = sc.label(lines, f["choose"])
            if not lab:
                if not f.get("optional"):
                    out.append({"field": f["choose"][0], "want": wants[0] if wants else "", "shows": "(not on the form)", "ok": False})
                continue
            row = sc.row(lines, lab)
            shows = row[0][0] if row else ""
            loose = not f.get("exact")
            ok = any(_is(shows, w) or (loose and _near(shows, w)) for w in wants)
            out.append({"field": f["choose"][0], "want": wants[0] if wants else "", "shows": shows, "ok": ok})
        elif "set" in f:
            want = _fmt(f["value"], item)
            if not want.strip():
                continue
            first = want.strip().splitlines()[0]
            lab = sc.label(lines, f["set"])
            if not lab:
                out.append({"field": f["set"][0], "want": first, "shows": "(not on the form)", "ok": False})
                continue
            # what the box shows: the label's row, or the lines just under it (a description box
            # holds several lines, and a "12/1000" counter can sit on the label row)
            cands = [t for t, _ in sc.row(lines, lab)]
            cands += [t for t, rc in sorted(lines, key=lambda x: x[1][1])
                      if 0 < _cy(rc) - _cy(lab) <= 70 and rc[0] >= lab[0] - 4]
            cands = [t for t in cands if _ocr_key(t) and not _COUNTER.match(t.strip())]
            best = max(((_set_match(t, first), t) for t in cands), default=((False, ""), ""), key=lambda x: x[0][0])
            (ok, note), shows = best
            out.append({"field": f["set"][0], "want": first, "shows": shows, "ok": ok == 2 or ok == 1,
                        **({"note": note} if note else {})})
    cats = [x for x in out if x["field"] == r["fields"][1]["choose"][0]] if len(r["fields"]) > 1 and "choose" in r["fields"][1] else []
    for f in r["fields"]:
        if f.get("radio") and "choose" in f:
            ok = bool(cats) and cats[0]["ok"]
            out.insert(0, {"field": f["choose"][0], "want": _fmt(f["option"][0] if isinstance(f["option"], list) else f["option"], item),
                           "shows": "(round buttons: right if the hair categories showed)", "ok": ok})
    return out


_DIGITS = re.compile(r"^\D{0,2}(\d{1,3}(?:[,.]\d{3})*|\d+)\D{0,2}$")


def _fee_button(lines, dlg):
    """The fee button at the bottom right ("80" with a Robux icon), left of Cancel on the same row."""
    d = dlg["rect"]
    cancel = next((rc for t, rc in lines if _is(t, "Cancel") and rc[1] > d[1] + 0.8 * (d[3] - d[1])), None)
    for t, rc in sorted(lines, key=lambda x: -x[1][0]):
        m = _DIGITS.match(t.strip())
        if not m or rc[1] < d[1] + 0.8 * (d[3] - d[1]) or rc[0] < d[0] + 0.5 * (d[2] - d[0]):
            continue
        if cancel and (abs(_cy(rc) - _cy(cancel)) > 14 or rc[0] > cancel[0]):
            continue
        return rc, int(re.sub(r"[,.]", "", m.group(1)))
    return None, None


_PAY_Q = re.compile(r"pay\s*(&|and)\s*submit", re.I)


def watch_upload(ctl, r, item, dlg_id):
    """Remember the screen as it is now (the windows open, the words in the upload window), so a
    later result check only counts what is NEW. Also registered so `/await-upload` can use it."""
    wins = ctl.d.studio_windows()
    rec = {"dlg": dlg_id, "item": dict(item), "recipe": r, "before": {w["id"] for w in wins}, "baseline": set()}
    w = next((x for x in wins if x["id"] == dlg_id), None)
    if w:
        rec["baseline"] = ({_ocr_key(t) for t, _ in (ctl.d.ocr(w["rect"]) or [])} |
                           {_ocr_key(t) for t in _texts(ctl, dlg_id, values=True)})
    ctl.pending_uploads[dlg_id] = rec
    return rec


def _visible(ctl, w):
    """Only read a window that is really showing (else OCR would read whatever covers it)."""
    rc = w["rect"]
    root = ctl.d.root_at((rc[0] + rc[2]) // 2, (rc[1] + rc[3]) // 2)
    return bool(root) and root.get("id") == w["id"]


def result_pass(ctl, rec):
    """One look for the upload's result. Returns ("uploaded", text), ("error", [texts]),
    ("closed", None) when the upload window went away without saying anything, or (None, None)."""
    r = rec["recipe"]
    wins = ctl.d.studio_windows()
    dlg = next((w for w in wins if w["id"] == rec["dlg"]), None)
    new = [w for w in wins if w["id"] not in rec["before"]]
    shown = []
    for w in new + ([dlg] if dlg else []):
        if not _visible(ctl, w):
            continue
        lines = [t for t, _ in (ctl.d.ocr(w["rect"]) or [])] + _texts(ctl, w["id"])
        if w is not dlg and w.get("title"):
            lines.append(w["title"])
        if any(_PAY_Q.search(t) for t in lines):
            continue  # Roblox's "Pay & Submit" question is not a result
        shown += [t for t in lines if _ocr_key(t) not in rec["baseline"]]
    bad = [t for t in shown if any(k in t.lower() for k in r["error_text"])]
    if bad:
        return "error", bad[:10]
    ok = [t for t in shown if any(k in t.lower() for k in r["success_text"])]
    if ok:
        return "uploaded", ok[0]
    if dlg is None and not new:
        return "closed", None
    return None, None


def mark_uploaded(ctl, item):
    if ctl.bridge and ctl.bridge.connected():
        ctl.bridge.command("mark_uploaded", item["title"], item=item.get("id"))
    ctl.mark_done(item["title"])


def _submit_by_screen(ctl, r, sc, item, note, steps, stop_at_confirm):
    """Full Access only, within a budget Noah set: the fee button, then Roblox's question
    "Are you sure you want to submit ...? Your Roblox account will be charged N." and Pay & Submit.
    With stop_at_confirm, stop at that question and leave it for Noah."""
    dlg = sc.dlg
    if ctl.mode != "full":
        raise FillError("submit", "Full Access isn't on. The form is filled: Noah checks it and clicks the Robux button.",
                        detail="not_full", window=dlg["id"])
    b = ctl.budget
    if not (b.get("max_uploads") or b.get("max_robux")):
        raise FillError("submit", "Full Access has no budget, so I won't pay for uploads. Noah: turn Full Access on again "
                                  "with a limit (uploads or Robux), or click the Robux button yourself.",
                        detail="no_budget", window=dlg["id"])
    lines = sc.read()
    btn, fee = _fee_button(lines, dlg)
    if not btn:
        raise FillError("submit", "I can't find the Robux fee button at the bottom of the upload window.", detail="no_submit",
                        ocr=_ocr_lines(ctl, dlg))
    before = {w["id"] for w in ctl.d.studio_windows()}
    ctl.fee_hint = fee
    try:
        ctl._bring_front(dlg)
        ctl._click_screen(int(_cx(btn)), int(_cy(btn)), "left", False, dlg, spend_as="Submit")
    finally:
        ctl.fee_hint = None
    note(f"clicked the fee button ({fee} Robux)")
    # Roblox's question, in its own small window
    t, ask, ask_lines = _Timer(ctl), None, []
    while t.elapsed() < 15 and ask is None:
        t.sleep(0.5)
        for w in _new_popups(ctl, before):
            got = list(ctl.d.ocr(w["rect"]) or [])
            if any(re.search(r"pay\s*(&|and)\s*submit", x.lower()) for x, _ in got):
                ask, ask_lines = w, got
                break
    if ask is None:
        raise FillError("submit", "I clicked the fee button but Roblox's \"Pay & Submit\" question didn't appear.",
                        detail="no_confirm", ocr=_ocr_lines(ctl, dlg))
    said = " ".join(x for x, _ in ask_lines)
    m = re.search(r"charged\s*(?:\D{0,3})(\d[\d,.]*)", said, re.I)
    charged = int(re.sub(r"[,.]", "", m.group(1))) if m else None
    if charged is not None and fee is not None and charged > fee:
        _click_text(ctl, ask, ask_lines, "Cancel")
        raise FillError("submit", f"Roblox asks for {charged} Robux, more than the {fee} on the button. I cancelled; Noah decides.",
                        detail="fee_changed", texts=[said[:300]])
    if stop_at_confirm or ctl.mode != "full":
        msg = (f"\"{item['title']}\" is ready to pay: Roblox asks \"{said[:160]}\". Noah: click Pay & Submit (or Cancel).")
        note(msg)
        watch_upload(ctl, r, item, dlg["id"])
        return {"ok": True, "stage": "confirm_open", "message": msg, "window": ask["id"], "dialog": dlg["id"],
                "steps": steps, "spent": dict(ctl.spent)}
    pay = next((rc for x, rc in ask_lines if re.search(r"pay\s*(&|and)\s*submit", x.lower())), None)
    rec = watch_upload(ctl, r, item, dlg["id"])  # before paying: only what appears after it counts
    ctl.fee_hint = charged or fee
    try:
        ctl._bring_front(ask)
        ctl._click_screen(int(_cx(pay)), int(_cy(pay)), "left", False, ask, spend_as="Pay & Submit")
    finally:
        ctl.fee_hint = None
    note(f"clicked Pay & Submit ({charged or fee} Robux)")
    t = _Timer(ctl)
    try:
        while t.elapsed() < r["result_timeout_s"]:
            t.sleep(1.0)
            if ctl.paused:
                raise FillError("submit", "Noah paused remote control during the upload. Check Studio.")
            got, said = result_pass(ctl, rec)
            if got == "error":
                raise FillError("submit", "Studio showed an error after Pay & Submit.", detail="submit_error", texts=said)
            if got == "uploaded":
                mark_uploaded(ctl, item)
                msg = f"\"{item['title']}\" uploaded ({said[:80]})."
                note(msg)
                return {"ok": True, "stage": "uploaded", "message": msg, "steps": steps, "spent": dict(ctl.spent)}
            if got == "closed":
                msg = (f"The upload window closed without a success message. \"{item['title']}\" is NOT marked uploaded: "
                       "check Creator Hub > Creations, then run `done` if it's there.")
                note(msg)
                return {"ok": True, "stage": "submitted_unconfirmed", "message": msg, "steps": steps, "spent": dict(ctl.spent)}
        raise FillError("submit", f"Nothing finished after Pay & Submit ({r['result_timeout_s']} s). Look at Studio.", detail="submit_timeout")
    finally:
        ctl.pending_uploads.pop(dlg["id"], None)


def _click_text(ctl, w, lines, text):
    hit = next((rc for x, rc in lines if _is(x, text)), None)
    if hit:
        ctl._click_screen(int(_cx(hit)), int(_cy(hit)), "left", False, w)
    return hit is not None


def _radio_screen(ctl, sc, f, wants, note):
    lines = sc.read()
    for w in wants:
        hit = next((rc for t, rc in lines if _is(t, w)), None)
        if hit:
            ctl._click_screen(int(_cx(hit)), int(_cy(hit)), "left", False, sc.dlg)
            ctl.sleep(0.8)
            note(f"{f['choose'][0]}: picked \"{w}\"")
            return
    if not f.get("optional"):
        raise FillError("fill", f"I can't see \"{wants[0]}\" for {f['choose'][0]} in the upload window.", detail="no_option")
    note(f"{f['choose'][0]}: no \"{wants[0]}\" option on screen (left as it is)")


def _cancel_discard(ctl, sc, note=None):
    """Roblox's upload form asks "Would you like to discard all changes?" when it gets Escape.
    If that question is showing, answer its Cancel - never Discard, never the form's own Cancel -
    so the filled form stays. Nothing is clicked unless the question and its Discard button show."""
    lines = sc.read()
    asks = [rc for t, rc in lines if "discard" in _norm(t).lower() and "?" in t]
    btns = [rc for t, rc in lines if _is(t, "Discard")]
    if not asks or not btns:
        return False
    d = btns[-1]  # the dialog's lines come after the form's
    cancels = [rc for t, rc in lines if _is(t, "Cancel") and abs(_cy(rc) - _cy(d)) <= 12]  # on Discard's row
    if not cancels:
        return False
    rc = min(cancels, key=lambda r: abs(_cx(r) - _cx(d)))
    ctl._click_screen(int(_cx(rc)), int(_cy(rc)), "left", False, sc.dlg)
    ctl.sleep(0.6)
    if note:
        note("Roblox asked to discard the form: answered Cancel (the form is kept)")
    return True


def _close_list(ctl, sc, px, py, lab, opened, names, note=None):
    """Close an open dropdown without choosing: click its box again, then (if it's still open) the
    field's label. Never Escape: on Roblox's upload form Escape asks to discard everything. Only
    clicks where the field still is (if the form moved, it clicks nothing)."""
    now = sc.label(sc.read(), names)
    if not now or abs(_cy(now) - _cy(lab)) > 8 or abs(_cx(now) - _cx(lab)) > 8:
        return False
    for x, y in ((px, py), (int(_cx(lab)), int(_cy(lab)))):
        ctl._click_screen(x, y, "left", False, sc.dlg)
        ctl.sleep(0.6)
        _cancel_discard(ctl, sc, note)
        still = [t for t, rc in sc.read() if (_norm(t), round(_cx(rc) / 8), round(_cy(rc) / 8)) in opened]
        if not still:
            return True
    return False


def _near(text, want):
    """OCR misread by one letter ("Hlair", "Hai r"): only for one-word options of 4+ letters,
    never for names (groups that look alike must match exactly)."""
    a, b = _ocr_key(text).replace(" ", ""), _ocr_key(want).replace(" ", "")
    if len(b) < 4 or " " in _norm(want) or abs(len(a) - len(b)) > 1 or not a or a[0] != b[0]:
        return False
    if len(a) == len(b):
        return sum(x != y for x, y in zip(a, b)) <= 1
    short, long_ = (a, b) if len(a) < len(b) else (b, a)
    return any(long_[:i] + long_[i + 1:] == short for i in range(len(long_)))


def _choose_screen(ctl, sc, f, wants, note, max_scrolls=40):
    """Open the dropdown next to its label, scroll its list until the option shows, click it, and
    check the dropdown now shows it. Only an exact match counts (several groups start "Secret").
    The list is whatever text appeared when it opened (above or below the box), and it's scrolled
    with the mouse over it until it stops changing."""
    name = f["choose"][0]
    lines = sc.read()
    lab = sc.label(lines, f["choose"])
    if not lab:
        if f.get("optional"):
            note(f"no {name} on the form (left as it is)")
            return
        raise FillError("fill", f"I can't find \"{name}\" in the upload window (read off the screen).", detail="no_box",
                        ocr=_ocr_lines(ctl, sc.dlg))
    row = sc.row(lines, lab)
    if row and any(_is(row[0][0], w) for w in wants):
        note(f"{name} already shows \"{row[0][0]}\"")
        return
    drop = row[0][1] if row else None
    px, py = (int(_cx(drop)), int(_cy(drop))) if drop else sc.box_point(lab)

    def key(t, rc):
        return (_norm(t), round(_cx(rc) / 8), round(_cy(rc) / 8))
    before = {key(t, rc) for t, rc in lines}
    ctl._click_screen(px, py, "left", False, sc.dlg)
    ctl.sleep(0.8)
    last, same, opened, seen = None, 0, set(), []
    loose = not f.get("exact")  # Creator must match exactly (look-alike groups)
    for _ in range(max_scrolls + 1):
        lines = sc.read()
        for w in wants:
            hit = next((rc for t, rc in lines if _is(t, w) and abs(_cy(rc) - _cy(lab)) > 12), None)
            if hit is None and loose:
                hit = next((rc for t, rc in lines if key(t, rc) not in before and _near(t, w)
                            and abs(_cy(rc) - _cy(lab)) > 12), None)
            if hit:
                ctl._click_screen(int(_cx(hit)), int(_cy(hit)), "left", False, sc.dlg)
                ctl.sleep(0.8)
                after = sc.row(sc.read(), sc.label(sc.read(), f["choose"]) or lab)
                if after and (_is(after[0][0], w) or (loose and _near(after[0][0], w))):
                    note(f"{name}: chose \"{w}\" (checked on screen)")
                    return
                raise FillError("fill", f"I clicked \"{w}\" in the {name} list, but the {name} box shows "
                                        f"\"{after[0][0] if after else '(nothing)'}\".", detail="not_chosen")
        # the open list: text that wasn't there before it opened (it may open above the box)
        listed = [(t, rc) for t, rc in lines if key(t, rc) not in before and abs(_cy(rc) - _cy(lab)) > 12]
        if not listed:
            break  # no list opened (or nothing new in it): never scroll the form itself
        opened |= {key(t, rc) for t, rc in listed}
        seen += [t for t, _ in listed if t not in seen]
        sig = tuple(t for t, _ in listed)
        same = same + 1 if sig == last else 0
        if same >= 2:
            break  # scrolling doesn't change it any more: the end of the list
        last = sig
        lx = int(sum(_cx(rc) for _, rc in listed) / len(listed))
        ly = int(sum(_cy(rc) for _, rc in listed) / len(listed))
        # small steps, so no row is skipped; then move the mouse off the list, so the row under it
        # isn't highlighted when it's read ("Hair" under the mouse was read as "nau")
        ctl.d.scroll(lx, ly, -2)
        if hasattr(ctl.d, "move"):
            ctl.d.move(int(_cx(lab)), int(_cy(lab)))
        ctl.sleep(0.6)
    closed = _close_list(ctl, sc, px, py, lab, opened, f["choose"], note) if opened else True
    raise FillError("fill", f"I opened the {name} list but couldn't find \"{wants[0]}\" in it"
                            + ("" if closed else " (and the list may still be open: check the form)") + ".",
                    detail="no_option", seen=seen[:60])


def _type_screen(ctl, sc, f, want, note):
    name = f["set"][0]
    lines = sc.read()
    lab = sc.label(lines, f["set"])
    if not lab:
        if f.get("optional"):
            return
        raise FillError("fill", f"I can't find the {name} box in the upload window (read off the screen).", detail="no_box")
    row = sc.row(lines, lab)
    if row and _ocr_key(row[0][0]).startswith(_ocr_key(want)[:40]):
        note(f"{name} already says \"{want[:40]}\"")
        return
    px, py = (int(_cx(row[0][1])), int(_cy(row[0][1]))) if row else sc.box_point(lab)
    ctl._click_screen(px, py, "left", False, sc.dlg)
    ctl.sleep(0.3)
    ctl.d.press("ctrl+a")
    ctl.d.paste(want)
    ctl.sleep(0.6)
    lines = sc.read()
    first = want.strip().splitlines()[0][:30]
    if any(_ocr_key(first)[:12] in _ocr_key(t) for t, _ in lines):
        note(f"{name} set (checked on screen)")
    else:
        note(f"{name} typed, but I can't read it back on screen - please check it")


def _wait_validation_screen(ctl, r, sc, note, baseline):
    t = _Timer(ctl)
    while True:
        shown = [x for x, _ in sc.read()]
        new = [x for x in shown if _ocr_key(x) not in baseline]
        bad = [x for x in new if any(k in x.lower() for k in r["error_text"])]
        if bad:
            raise FillError("check", "Roblox's upload check found problems.", detail="validation_failed", texts=bad[:10])
        if any(k in x.lower() for x in shown for k in r["validation_ok_text"]):
            note("Roblox's upload check passed (\"Validation Succeeded\")")
            return
        if t.elapsed() >= r["validation_timeout_s"]:
            raise FillError("check", f"Roblox's upload check didn't finish in {r['validation_timeout_s']} s.", detail="validation_timeout")
        if ctl.paused:
            raise FillError("check", "Noah paused remote control.", detail="paused")
        t.sleep(1.0)


def _ocr_lines(ctl, w):
    try:
        found = ctl.d.ocr(w["rect"])
    except Exception:  # noqa: BLE001
        found = None
    if not found:
        return []
    return [{"text": t, "x": (r[0] + r[2]) // 2 - w["rect"][0], "y": (r[1] + r[3]) // 2 - w["rect"][1]} for t, r in found][:80]


def _matching(texts, words):
    hits = []
    for t in texts:
        lt = t.lower()
        if any(w in lt for w in words):
            hits.append(t)
    return hits


def _wait_control(ctl, dlg, kind, labels, timeout):
    t = _Timer(ctl)
    while True:
        c = ctl.d.find_control(dlg["id"], kind, labels)
        if c or t.elapsed() >= timeout:
            return c
        t.sleep(0.5)


def _wait_validation(ctl, r, dlg, note, baseline):
    """After the asset type is picked, Roblox checks the item. Wait for it to pass (or its errors)."""
    t = _Timer(ctl)
    while True:
        texts = _texts(ctl, dlg["id"])
        errors = _problems(r, texts, baseline)
        texts = _new(texts, baseline)
        if errors:
            raise FillError("check", "Roblox's upload check found problems.", detail="validation_failed", texts=errors[:10])
        ok = _matching(texts, r["validation_ok_text"])
        title_box = ctl.d.find_control(dlg["id"], "edit", _first_field(r))
        if ok or (title_box and t.elapsed() >= 2.0):
            note("Roblox's upload check passed" if ok else "the Title box is there (upload check done)")
            return
        if t.elapsed() >= r["validation_timeout_s"]:
            if title_box:
                return
            raise FillError("check", f"Roblox's upload check didn't finish in {r['validation_timeout_s']} s.", detail="validation_timeout")
        if ctl.paused:
            raise FillError("check", "Noah paused remote control.", detail="paused")
        t.sleep(1.0)


def _set_box(ctl, dlg, labels, want):
    """Put text in a box: straight through Windows (no clipboard) when it can, else click + paste.
    Then read it back until it matches (Qt can be slow to paste)."""
    if hasattr(ctl.d, "set_text") and ctl.d.set_text(dlg["id"], labels, want):
        return True
    ctrl = ctl.d.find_control(dlg["id"], "edit", labels)
    if not ctrl:
        return False
    rr = ctrl["rect"]
    ctl._click_screen((rr[0] + rr[2]) // 2, (rr[1] + rr[3]) // 2, "left", False, dlg)
    ctl.d.press("ctrl+a")
    ctl.d.paste(want)
    t = _Timer(ctl)
    got = None
    while t.elapsed() < 2.0:
        t.sleep(0.2)
        got = ctl.d.control_value(dlg["id"], "edit", labels)
        if got is None or _norm(got) == _norm(want):
            return True
    raise FillError("fill", f"The {labels[0]} box shows \"{(got or '')[:60]}\" instead of what I typed.")


def run(ctl, title, submit=False, stop_at_confirm=False):
    """Fill one item's form. The result also says how long it took ("seconds") and when each
    step was noted ("step_times", seconds since the start, one per entry in "steps")."""
    t0 = time.monotonic()
    times = []
    out = _run(ctl, title, submit, stop_at_confirm, times, t0)
    out["seconds"] = round(time.monotonic() - t0, 1)
    out["step_times"] = times
    return out


def _run(ctl, title, submit, stop_at_confirm, times, t0):
    from .server import Refused  # here, not at the top: server imports this module

    steps = []
    stage = ["item"]

    def note(text):
        steps.append(text)
        times.append(round(time.monotonic() - t0, 1))
        ctl.on_event("fill-item: " + text)

    def at(name):
        stage[0] = name

    from .version import VERSION
    info = ctl.bridge.plugin_info() if ctl.bridge and ctl.bridge.connected() else None
    note(f"Studio Control {VERSION}" + (f", plugin {', '.join(info['versions'])}" if info else ""))
    if info and info["warning"]:
        note("WARNING: " + info["warning"])

    r = _recipe(ctl)
    try:
        try:
            if submit and ctl.mode != "full":
                raise FillError("submit", "Submitting needs Full Access, which only Noah can turn on. Fill without --submit and tell Noah it's ready.")
            ctl._guard(wait=True)
            item, from_plugin = _find_item(ctl, title)
            item = dict(item)
            item.setdefault("category", "Hair")

            # 1. plugin: clean, check, select
            at("prep")
            if ctl.bridge and ctl.bridge.connected():
                res = ctl.bridge.command("prep", item["title"], timeout=90, item=item.get("id"))
                if not res.get("ok"):
                    raise FillError("prep", res.get("message") or "The plugin couldn't get the item ready.",
                                    problems=(res.get("item") or {}).get("problems"))
                note(f"plugin selected \"{item['title']}\" ({res.get('message') or 'ready'})")
            else:
                note("the plugin's AI helper mode is off - using whatever is selected in Studio")

            # 2-3. open Save to Roblox (unless it's already open), and check it really opened
            at("open")
            dlg = _open_dialog(ctl, r, item, note)
            if dlg["id"] in _not_form_windows(ctl):  # never type into the main Studio window
                raise FillError("open", "The window I found is Studio's main window, not Save to Roblox.", detail="main_window")
            ctl._bring_front(dlg)

            at("fill")
            if _blind(ctl, dlg, r) and hasattr(ctl.d, "ocr") and ctl.d.ocr(dlg["rect"]):
                # Studio draws this window itself: Windows can't see its boxes, so fill it by reading
                # the screen (same order, same checks)
                return _fill_by_screen(ctl, r, dlg, item, note, at, submit, steps, stop_at_confirm)
            if _blind(ctl, dlg, r):
                raise FillError(
                    "fill",
                    f"\"{dlg['title']}\" is open, but Windows can't see the boxes inside it (Studio draws this window itself). "
                    "Fill it by hand: use the `ocr` list below (text + x/y in the window) or `shot`, then `click` / `type` / `select --at`.",
                    detail="form_not_readable", window=dlg["id"], ocr=_ocr_lines(ctl, dlg))
            baseline = set(_texts(ctl, dlg["id"]))  # words already on the form (hints like "must not exceed...")

            # 4-5. fill + verify, in Roblox's order
            for f in r["fields"]:
                ctl._guard(wait=True)
                if "wait" in f:
                    at("check")
                    _wait_validation(ctl, r, dlg, note, baseline)
                    baseline = set(_texts(ctl, dlg["id"]))
                    at("fill")
                elif "set" in f:
                    want = _fmt(f["value"], item)
                    if not _wait_control(ctl, dlg, "edit", f["set"], 5.0) and not f.get("optional"):
                        raise FillError("fill", f"I couldn't find the {f['set'][0]} box. Use `studioctl text` to see the window's labels.",
                                        detail="no_box")
                    if _set_box(ctl, dlg, f["set"], want):
                        note(f"{f['set'][0]} set")
                elif "choose" in f:
                    options = f["option"] if isinstance(f["option"], list) else [f["option"]]
                    wants = []
                    for o in options:
                        w = _fmt(o, item).strip()
                        if w and w not in wants:
                            wants.append(w)
                    for w in wants:
                        if ctl.policy.blocked_click([(w, "ListItem")], ctl.mode):
                            raise FillError("fill", f"\"{w}\" isn't something I'm allowed to choose.")
                    chosen = None
                    for label in f["choose"]:
                        for w in wants:
                            res = ctl.d.select_uia(dlg["id"], label, w)
                            if res:
                                chosen = res["chosen"]
                                break
                        if chosen:
                            break
                    if not chosen:
                        if f.get("optional"):
                            continue
                        raise FillError("fill", f"I couldn't pick \"{wants[0]}\" for {f['choose'][0]}. Do it with `studioctl select \"{f['choose'][0]}\" \"{wants[0]}\" --at X Y`, then run fill-item again.",
                                        detail="no_choice")
                    note(f"{f['choose'][0]}: {chosen}")

            at("check")
            errors = _problems(r, _texts(ctl, dlg["id"]), baseline)
            if errors:
                raise FillError("check", "Studio shows a problem in the window.", detail="form_error", texts=errors[:10])

            if not submit:
                msg = f"\"{item['title']}\" is filled in. Noah: please check it and click Submit."
                note(msg)
                watch_upload(ctl, r, item, dlg["id"])
                return {"ok": True, "stage": "filled", "message": msg, "window": dlg["id"], "dialog": dlg["id"], "steps": steps}

            # 6. Full Access: submit + confirm
            at("submit")
            if ctl.mode != "full":
                raise FillError("submit", "Full Access ended before Submit. Tell Noah the item is filled in.")
            btn = ctl.d.find_control(dlg["id"], "button", r["submit"])
            if not btn:
                raise FillError("submit", "I couldn't find the Submit button.", detail="no_submit")
            br = btn["rect"]
            before = {w["id"] for w in ctl.d.studio_windows()}  # before clicking, so a fee pop-up counts as new
            labels_before = set(_texts(ctl, dlg["id"]))
            ctl._click_screen((br[0] + br[2]) // 2, (br[1] + br[3]) // 2, "left", False, dlg, spend_as="Submit")
            note("clicked Submit")
            t, confirmed = _Timer(ctl), False
            while t.elapsed() < r["result_timeout_s"]:
                t.sleep(1.0)
                if ctl.paused:
                    raise FillError("submit", "Noah paused remote control during the upload. Check Studio.")
                wins = ctl.d.studio_windows()
                new = [w for w in wins if w["id"] not in before]
                texts = []
                for w in new:
                    texts += _texts(ctl, w["id"]) + [w["title"] or ""]
                if any(x["id"] == dlg["id"] for x in wins):
                    texts += _new(_texts(ctl, dlg["id"]), labels_before)
                errors = _problems(r, texts, labels_before)
                if errors:
                    raise FillError("submit", "Studio showed an error after Submit.", detail="submit_error", texts=errors[:10])
                if new and not confirmed:
                    cb = ctl.d.find_control(new[0]["id"], "button", r["confirm"])
                    if cb:
                        if ctl.mode != "full":
                            raise FillError("submit", "Full Access ended before the fee confirmation. Tell Noah.")
                        ctl._bring_front(new[0])
                        cr = cb["rect"]
                        ctl._click_screen((cr[0] + cr[2]) // 2, (cr[1] + cr[3]) // 2, "left", False, new[0], spend_as="Confirm")
                        confirmed = True
                        note(f"confirmed \"{cb.get('name') or 'OK'}\"")
                        continue
                ok_texts = _matching(texts, r["success_text"])
                if ok_texts:
                    mark_uploaded(ctl, item)
                    msg = f"\"{item['title']}\" uploaded ({ok_texts[0][:80]})."
                    note(msg)
                    return {"ok": True, "stage": "uploaded", "message": msg, "steps": steps, "spent": dict(ctl.spent)}
                if not any(x["id"] == dlg["id"] for x in wins) and not new:
                    # closed without saying it worked: could be done, could be cancelled - don't guess
                    msg = (f"The upload window closed without a success message. \"{item['title']}\" is NOT marked uploaded: "
                           "check Creator Hub > Creations, then run `done` if it's there.")
                    note(msg)
                    return {"ok": True, "stage": "submitted_unconfirmed", "message": msg, "steps": steps, "spent": dict(ctl.spent)}
            raise FillError("submit", f"Nothing finished after Submit ({r['result_timeout_s']} s). Look at Studio.", detail="submit_timeout")
        except Refused as e:  # a safety check said no: report it as this step's stop
            raise FillError(stage[0], f"Studio Control refused: {e}", detail="refused") from None
    except FillError as e:
        step = STEPS.get(e.stage, e.stage)
        msg = f"Stopped at step {step}: {e}"
        note("STOPPED: " + msg)
        out = {"ok": False, "stage": e.stage, "failed_step": step, "message": msg, "steps": steps, **e.extra}
        if e.detail:
            out["detail"] = e.detail
        return out
