"""fill-item: does one item's whole Save to Roblox form on Noah's PC, without the AI looking.

  1. (plugin's Grok Bot mode on) the plugin cleans + checks the item and selects it in Studio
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

DEFAULT_RECIPE = {
    "dialog_titles": ["save to roblox", "asset configuration", "create", "upload", "publish", "configure"],
    "menu_item": ["Save to Roblox"],
    "fields": [
        {"set": ["Title", "Name"], "value": "{title}"},
        {"set": ["Description"], "value": "{description}"},
        {"choose": ["Asset Type", "Type"], "option": "Avatar Item", "optional": True},
        {"choose": ["Category", "Accessory Type", "Subcategory", "Item Type", "Avatar Item Type"], "option": "{category}"},
        {"choose": ["Creator", "Owner", "Group", "Publish As", "Upload As"], "option": "{creator}"},
    ],
    "submit": ["Submit", "Save", "Upload", "Create"],
    "confirm": ["Confirm", "Buy", "Pay", "Purchase", "Submit", "OK", "Yes"],
    "success_text": ["success", "successfully", "uploaded", "submitted", "in review", "has been created", "has been saved"],
    "error_text": ["error", "failed", "not part of the approved", "moderat", "rejected", "invalid", "exceed", "too many", "insufficient"],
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


def _recipe(ctl):
    r = dict(DEFAULT_RECIPE)
    r.update(ctl.fill_recipe or {})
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
    return ctl.d.find_control(w["id"], "edit", _first_field(r)) is not None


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
        return None, ("no_selection", "nothing is selected in Studio's Explorer (turn on the plugin's Grok Bot mode, or select the item)")

    rows = ctl.d.explorer_rows(item["title"]) if hasattr(ctl.d, "explorer_rows") else []
    if not rows:
        sel = ctl.d.explorer_selected()  # Windows sees a highlighted row in the Explorer pane
        if sel and b.command("is_selected", item["title"], item=item["id"]).get("ok"):
            return sel, None
        return None, ("no_row", f"I can't see a row called \"{item['title']}\" in the Explorer pane "
                                "(is the Explorer open and the item scrolled into view?)")
    # Click each same-named Explorer row (e.g. the item's folder and the Accessory) until the plugin
    # confirms Studio has exactly this Accessory selected. The selection is cleared first, so a click
    # that lands somewhere else (like the Properties panel) can't look like a match.
    main = _main(ctl)
    seen = []
    for cand in _rank_rows(rows, item.get("path")):
        rr = cand["rect"]
        b.command("deselect", item["title"], item=item["id"])
        ctl._bring_front(main)
        ctl._click_screen((rr[0] + rr[2]) // 2, (rr[1] + rr[3]) // 2, "left", False, main)
        ctl.sleep(0.3)
        res = b.command("is_selected", item["title"], item=item["id"])
        if res.get("ok"):
            note(f"selected the right Explorer row (y={(rr[1] + rr[3]) // 2}, checked with the plugin)")
            return rr, None
        seen.append(f"y={(rr[1] + rr[3]) // 2}: {res.get('message')}")
    # put the plugin's selection back for next time
    b.command("select", item["title"], item=item["id"])
    return None, ("wrong_selection", f"I clicked each of the {len(rows)} Explorer rows called \"{item['title']}\" but none "
                                     "selected the Accessory itself (" + "; ".join(seen) + ")")


def _open_dialog(ctl, r, item, note):
    """Open Save to Roblox for the selected item and check it really opened. Returns the window."""
    skip = _not_form_windows(ctl)
    dlg = _dialog(ctl, r, skip)
    if dlg is not None and _is_form(ctl, r, dlg):
        note(f"using the open \"{dlg['title']}\" window")
        return dlg

    attempts = max(1, int(r.get("open_attempts") or 1))
    last = None
    for attempt in range(1, attempts + 1):
        if attempt > 1:
            stale = _dialog(ctl, r, _not_form_windows(ctl))
            if stale is not None:  # the window from the last try is open but was empty: give it more time
                note(f"retrying: waiting again for \"{stale['title']}\" to show its form")
                waited = 0.0
                while not _is_form(ctl, r, stale) and waited < r["form_timeout_s"]:
                    ctl.sleep(0.5)
                    waited += 0.5
                if _is_form(ctl, r, stale):
                    note(f"opened \"{stale['title']}\" (try {attempt})")
                    return stale
                continue
            ctl.d.press("escape")  # close a stray menu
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

        # b) right-click it, find "Save to Roblox..." in the menu
        main = _main(ctl)
        skip = _not_form_windows(ctl)
        before = {w["id"] for w in ctl.d.studio_windows()}
        ctl._bring_front(main)
        ctl._click_screen((row[0] + row[2]) // 2, (row[1] + row[3]) // 2, "right", False, main)
        menu, waited = None, 0.0
        while menu is None and waited < 2.0:
            ctl.sleep(0.4)
            waited += 0.4
            menu = ctl.d.find_menu_item(r["menu_item"])
        if not menu:
            offered = ctl.d.menu_items() if hasattr(ctl.d, "menu_items") else []
            ctl.d.press("escape")
            last = ("no_menu_item", "the right-click menu had no \"Save to Roblox\" item"
                    + (f" (it offered: {', '.join(offered[:12])})" if offered else " (no menu appeared)")
                    + f"; I right-clicked at x={(row[0] + row[2]) // 2}, y={(row[1] + row[3]) // 2}")
            continue
        note("the right-click menu has \"Save to Roblox\"")
        ctl._click_screen((menu[0] + menu[2]) // 2, (menu[1] + menu[3]) // 2, "left", False, main)
        note("clicked \"Save to Roblox...\" in the right-click menu")

        # c) a NEW window must appear (not the main Studio window)
        dlg, waited = None, 0.0
        while dlg is None and waited < r["dialog_timeout_s"]:
            ctl.sleep(0.5)
            waited += 0.5
            if ctl.paused:
                raise FillError("open", "Noah paused remote control.", detail="paused")
            dlg = _dialog(ctl, r, before | skip)
            if dlg is None:  # a new window with an unexpected title still counts if it has the form
                for w in ctl.d.studio_windows():
                    if w["id"] not in before and w["id"] not in skip and not _is_main(w) and _is_form(ctl, r, w):
                        dlg = w
                        break
        if dlg is None:
            last = ("no_window", f"I clicked \"Save to Roblox...\" but no new window opened within {r['dialog_timeout_s']} s"
                                 f" (Studio's windows: {', '.join(_titles(ctl))})")
            continue

        # d) and it must actually be the form (its Title box is there)
        waited = 0.0
        while not _is_form(ctl, r, dlg) and waited < r["form_timeout_s"]:
            ctl.sleep(0.5)
            waited += 0.5
        if not _is_form(ctl, r, dlg):
            last = ("not_a_form", f"the window \"{dlg['title']}\" opened but has no {_first_field(r)[0]} box after {r['form_timeout_s']} s"
                                  " (run `studioctl text --window " + str(dlg["id"]) + "` to see its labels)")
            continue
        note(f"opened \"{dlg['title']}\" (try {attempt})")
        return dlg

    raise FillError("open", f"Save to Roblox didn't open after {attempts} tries: {last[1]}.", detail=last[0],
                    windows=_titles(ctl))


def _texts(ctl, wid):
    out = []
    for e in ctl.d.window_elements(wid) or []:
        for k in ("name", "value"):
            if e.get(k):
                out.append(e[k])
    return out


def _matching(texts, words):
    hits = []
    for t in texts:
        lt = t.lower()
        if any(w in lt for w in words):
            hits.append(t)
    return hits


def run(ctl, title, submit=False):
    steps = []

    def note(text):
        steps.append(text)
        ctl.on_event("fill-item: " + text)

    r = _recipe(ctl)
    try:
        if submit and ctl.mode != "full":
            raise FillError("submit", "Submitting needs Full Access, which only Noah can turn on. Fill without --submit and tell Noah it's ready.")
        ctl._guard(wait=True)
        item, from_plugin = _find_item(ctl, title)
        item = dict(item)
        item.setdefault("category", "Hair")

        # 1. plugin: clean, check, select
        if ctl.bridge and ctl.bridge.connected():
            res = ctl.bridge.command("prep", item["title"], item=item.get("id"))
            if not res.get("ok"):
                raise FillError("prep", res.get("message") or "The plugin couldn't get the item ready.",
                                problems=(res.get("item") or {}).get("problems"))
            note(f"plugin selected \"{item['title']}\" ({res.get('message') or 'ready'})")
        else:
            note("plugin's Grok Bot mode is off - using whatever is selected in Studio")

        # 2-3. open Save to Roblox (unless it's already open), and check it really opened
        dlg = _open_dialog(ctl, r, item, note)
        if dlg["id"] in _not_form_windows(ctl):  # never type into the main Studio window
            raise FillError("open", "The window I found is Studio's main window, not Save to Roblox.", detail="main_window")
        ctl._bring_front(dlg)

        # 4-5. fill + verify
        for f in r["fields"]:
            ctl._guard(wait=True)
            if "set" in f:
                want = _fmt(f["value"], item)
                ctrl = ctl.d.find_control(dlg["id"], "edit", f["set"])
                if not ctrl:
                    if f.get("optional"):
                        continue
                    raise FillError("fill", f"I couldn't find the {f['set'][0]} box. Use `studioctl text` to see the window's labels and tell Noah.")
                rr = ctrl["rect"]
                ctl._click_screen((rr[0] + rr[2]) // 2, (rr[1] + rr[3]) // 2, "left", False, dlg)
                ctl.d.press("ctrl+a")
                ctl.d.paste(want)
                ctl.sleep(0.15)
                got = ctl.d.control_value(dlg["id"], "edit", f["set"])
                if got is not None and _norm(got) != _norm(want):
                    raise FillError("fill", f"The {f['set'][0]} box shows \"{(got or '')[:60]}\" instead of what I typed.")
                note(f"{f['set'][0]} set")
            elif "choose" in f:
                want = _fmt(f["option"], item)
                bad = ctl.policy.blocked_click([(want, "ListItem")], ctl.mode)
                if bad:
                    raise FillError("fill", f"\"{want}\" isn't something I'm allowed to choose.")
                chosen = None
                for label in f["choose"]:
                    res = ctl.d.select_uia(dlg["id"], label, want)
                    if res:
                        chosen = res["chosen"]
                        break
                if not chosen:
                    if f.get("optional"):
                        continue
                    raise FillError("fill", f"I couldn't pick \"{want}\" for {f['choose'][0]}. Do it with `studioctl select \"{f['choose'][0]}\" \"{want}\" --at X Y`, then run fill-item again.")
                note(f"{f['choose'][0]}: {chosen}")

        errors = _matching(_texts(ctl, dlg["id"]), r["error_text"])
        if errors:
            raise FillError("check", "Studio shows a problem in the window.", texts=errors[:10])

        if not submit:
            msg = f"\"{item['title']}\" is filled in. Noah: please check it and click Submit."
            note(msg)
            return {"ok": True, "stage": "filled", "message": msg, "window": dlg["id"], "steps": steps}

        # 6. Full Access: submit + confirm
        btn = ctl.d.find_control(dlg["id"], "button", r["submit"])
        if not btn:
            raise FillError("submit", "I couldn't find the Submit button.")
        br = btn["rect"]
        before = {w["id"] for w in ctl.d.studio_windows()}  # before clicking, so a fee pop-up counts as new
        ctl._click_screen((br[0] + br[2]) // 2, (br[1] + br[3]) // 2, "left", False, dlg)
        note("clicked Submit")
        waited, confirmed = 0.0, False
        while waited < r["result_timeout_s"]:
            ctl.sleep(1.0)
            waited += 1.0
            if ctl.paused:
                raise FillError("submit", "Noah paused remote control during the upload. Check Studio.")
            new = [w for w in ctl.d.studio_windows() if w["id"] not in before]
            texts = []
            for w in new + [x for x in ctl.d.studio_windows() if x["id"] == dlg["id"]]:
                texts += _texts(ctl, w["id"]) + [w["title"] or ""]
            errors = _matching(texts, r["error_text"])
            if errors:
                raise FillError("submit", "Studio showed an error after Submit.", texts=errors[:10])
            if new and not confirmed:
                cb = ctl.d.find_control(new[0]["id"], "button", r["confirm"])
                if cb:
                    ctl._bring_front(new[0])
                    cr = cb["rect"]
                    ctl._click_screen((cr[0] + cr[2]) // 2, (cr[1] + cr[3]) // 2, "left", False, new[0])
                    confirmed = True
                    note(f"confirmed \"{cb.get('name') or 'OK'}\"")
                    continue
            ok_texts = _matching(texts, r["success_text"])
            still_open = any(w["id"] == dlg["id"] for w in ctl.d.studio_windows())
            if ok_texts or (not still_open and not new):
                if ctl.bridge and ctl.bridge.connected():
                    ctl.bridge.command("mark_uploaded", item["title"], item=item.get("id"))
                ctl.mark_done(item["title"])
                msg = f"\"{item['title']}\" uploaded" + (f" ({ok_texts[0][:80]})" if ok_texts else "") + "."
                note(msg)
                return {"ok": True, "stage": "uploaded", "message": msg, "steps": steps, "spent": dict(ctl.spent)}
        raise FillError("submit", "Nothing finished after Submit (60 s). Look at Studio.")
    except FillError as e:
        step = STEPS.get(e.stage, e.stage)
        msg = f"Stopped at step {step}: {e}"
        note("STOPPED: " + msg)
        out = {"ok": False, "stage": e.stage, "failed_step": step, "message": msg, "steps": steps, **e.extra}
        if e.detail:
            out["detail"] = e.detail
        return out
