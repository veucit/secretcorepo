"""fill-item: does one item's whole Save to Roblox form on Noah's PC, without the AI looking.

  1. (plugin's Grok Bot mode on) the plugin cleans + checks the item and selects it in Studio
  2. right-click the selected item in the Explorer > "Save to Roblox..."
  3. wait for the Save to Roblox window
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
    "dialog_timeout_s": 15,
    "result_timeout_s": 60,
}


class FillError(Exception):
    def __init__(self, stage, message, **extra):
        super().__init__(message)
        self.stage = stage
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
        it = b.find(title)
        if it:
            return it, True
    try:
        for it in ctl.upload_list()["items"]:
            if _norm(it.get("title")).lower() == _norm(title).lower():
                return it, False
    except Exception:  # noqa: BLE001 - Refused when no list is loaded
        pass
    raise FillError("item", f"\"{title}\" isn't in the plugin's items or the upload list. Run `studioctl items`.")


def _dialog(ctl, r, before_ids):
    for w in ctl.d.studio_windows():
        t = (w["title"] or "").lower()
        if any(k in t for k in r["dialog_titles"]) and (before_ids is None or w["id"] not in before_ids):
            return w
    return None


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
            res = ctl.bridge.command("prep", item["title"])
            if not res.get("ok"):
                raise FillError("prep", res.get("message") or "The plugin couldn't get the item ready.",
                                problems=(res.get("item") or {}).get("problems"))
            note(f"plugin selected \"{item['title']}\" ({res.get('message') or 'ready'})")
        else:
            note("plugin's Grok Bot mode is off - using whatever is selected in Studio")

        # 2-3. open Save to Roblox (unless it's already open)
        dlg = _dialog(ctl, r, None)
        if dlg is None:
            row = ctl.d.explorer_selected()
            if not row:
                raise FillError("open", "Nothing is selected in Studio's Explorer. Turn on the plugin's Grok Bot mode, or select the item.")
            before = {w["id"] for w in ctl.d.studio_windows()}
            main = max(ctl.d.studio_windows(), key=lambda w: (w["rect"][2] - w["rect"][0]) * (w["rect"][3] - w["rect"][1]))
            ctl._bring_front(main)
            ctl._click_screen((row[0] + row[2]) // 2, (row[1] + row[3]) // 2, "right", False, main)
            ctl.sleep(0.4)
            menu = ctl.d.find_menu_item(r["menu_item"])
            if not menu:
                ctl.d.press("escape")
                raise FillError("open", "The right-click menu had no \"Save to Roblox\" item. Is the selected thing an Accessory?")
            ctl._click_screen((menu[0] + menu[2]) // 2, (menu[1] + menu[3]) // 2, "left", False, main)
            waited = 0.0
            while dlg is None and waited < r["dialog_timeout_s"]:
                ctl.sleep(0.5)
                waited += 0.5
                if ctl.paused:
                    raise FillError("open", "Noah paused remote control.")
                dlg = _dialog(ctl, r, before)
            if dlg is None:
                raise FillError("open", "The Save to Roblox window didn't open.")
            note(f"opened \"{dlg['title']}\"")
        else:
            note(f"using the open \"{dlg['title']}\" window")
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
                    ctl.bridge.command("mark_uploaded", item["title"])
                ctl.mark_done(item["title"])
                msg = f"\"{item['title']}\" uploaded" + (f" ({ok_texts[0][:80]})" if ok_texts else "") + "."
                note(msg)
                return {"ok": True, "stage": "uploaded", "message": msg, "steps": steps, "spent": dict(ctl.spent)}
        raise FillError("submit", "Nothing finished after Submit (60 s). Look at Studio.")
    except FillError as e:
        note("STOPPED: " + str(e))
        return {"ok": False, "stage": e.stage, "message": str(e), "steps": steps, **e.extra}
