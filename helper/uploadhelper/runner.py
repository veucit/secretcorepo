"""Fills Studio's Save to Roblox window for one item, and moves to the next when Noah says.

Safety rules enforced here (see tests/test_runner.py):
  * Never clicks Submit unless auto-submit was armed by typing SUBMIT this run.
  * Never confirms a payment/fee prompt, never types a price, never touches anything outside
    the Save to Roblox window (every click is checked against the window's rectangle).
  * Stops - and says why in plain words - if the window isn't there, Studio isn't in front,
    a new window/message appears, a field doesn't take the text, or the item can't be matched.
  * should_stop() is checked between every action (the kill switch also ends the process).

The driver does the actual screen work (driver_windows.py on Windows; a fake in tests):
  find_dialog(cal) -> Dialog | None          studio_in_front() -> bool
  window_titles() -> set[str]                dialog_texts(dialog) -> set[str]
  control_center(dialog, uia) -> (x, y)|None click(x, y)
  select_all(); paste(text); copy_selected() -> str; press_escape()
  wait_modifiers_released(); sleep(seconds)
"""

from dataclasses import dataclass

from . import safety


@dataclass
class Dialog:
    origin: tuple  # (x, y) top-left
    rect: tuple  # (left, top, right, bottom)
    source: str  # "window" or "image"
    ref: object = None  # driver's handle (UIA wrapper), if any


@dataclass
class Outcome:
    kind: str  # "review" | "submitted" | "stopped"
    message: str
    index: int = None


class Stop(Exception):
    pass


DEFAULTS = {
    "dialog_timeout_s": 10,
    "next_dialog_timeout_s": 120,
    "after_submit_timeout_s": 15,
    "dropdown_wait_s": 0.6,
    "step_wait_s": 0.25,
}


def _same_text(a, b):
    def n(s):
        return "\n".join(line.rstrip() for line in (s or "").replace("\r\n", "\n").replace("\r", "\n").strip().split("\n"))

    return n(a) == n(b)


class Runner:
    def __init__(self, driver, queue, cal, autosubmit, settings=None, should_stop=None, on_progress=None, progress_path=None):
        self.d = driver
        self.q = queue
        self.cal = cal
        self.auto = autosubmit
        self.s = dict(DEFAULTS)
        self.s.update(settings or {})
        self.should_stop = should_stop or (lambda: False)
        self.on_progress = on_progress or (lambda msg: None)
        self.progress_path = progress_path
        self.filled_index = None  # item whose details are in the open window (awaiting Submit)

    # helpers ---------------------------------------------------------------------------------
    def _check(self):
        if self.should_stop():
            raise Stop("Stopped.")

    def _wait_dialog(self, timeout):
        waited = 0.0
        while True:
            self._check()
            dialog = self.d.find_dialog(self.cal)
            if dialog:
                return dialog
            if waited >= timeout:
                return None
            self.d.sleep(0.5)
            waited += 0.5

    def _point(self, dialog, spot, what):
        p = None
        if spot.uia:
            p = self.d.control_center(dialog, spot.uia)
        if p is None:
            p = (dialog.origin[0] + spot.dx, dialog.origin[1] + spot.dy)
        if not safety.inside(p, dialog.rect):
            raise Stop(f"The {what} spot is outside the Save to Roblox window. Please calibrate again.")
        return p

    def _click(self, dialog, spot, what):
        self._check()
        if not self.d.studio_in_front():
            raise Stop("Studio isn't the window in front any more. Click on Studio, then press Fill again.")
        x, y = self._point(dialog, spot, what)
        self.d.click(x, y)
        self.d.sleep(self.s["step_wait_s"])

    def _watch(self, dialog, base_titles, base_texts):
        """Stop if a new window or a worrying new message appeared since we started."""
        new_titles = self.d.window_titles() - base_titles
        new_texts = self.d.dialog_texts(dialog) - base_texts
        kind, text = safety.classify(list(new_titles) + list(new_texts))
        if kind:
            raise Stop(safety.stop_message(kind, text))
        if new_titles:
            raise Stop(safety.stop_message("window", sorted(new_titles)[0]))

    def _set_field(self, dialog, spot, what, text, base_titles, base_texts):
        self._click(dialog, spot, what)
        self.d.select_all()
        self.d.paste(text)
        self.d.sleep(self.s["step_wait_s"])
        self._check()
        self.d.select_all()
        got = self.d.copy_selected()
        if not _same_text(got, text):
            raise Stop(f"The {what} didn't take the text (it shows \"{(got or '')[:60]}\"). Check the window, then press Fill again.")
        self._watch(dialog, base_titles, base_texts)

    def _pick(self, dialog, dropdown_spot, option_spot, what, base_titles, base_texts):
        self._click(dialog, dropdown_spot, what + " list")
        self.d.sleep(self.s["dropdown_wait_s"])
        self._check()
        x, y = (dialog.origin[0] + option_spot.dx, dialog.origin[1] + option_spot.dy)
        if option_spot.uia:
            found = self.d.control_center(dialog, option_spot.uia)
            if found:
                x, y = found
        if not safety.inside((x, y), dialog.rect):
            self.d.press_escape()
            raise Stop(f"The {what} choice is outside the Save to Roblox window. Please calibrate again.")
        if not self.d.studio_in_front():
            raise Stop("Studio isn't the window in front any more. Click on Studio, then press Fill again.")
        self.d.click(x, y)
        self.d.sleep(self.s["step_wait_s"])
        self._watch(dialog, base_titles, base_texts)

    # main actions ------------------------------------------------------------------------------
    def fill(self):
        """Fill the open Save to Roblox window. Returns an Outcome; never raises."""
        try:
            return self._fill()
        except Stop as e:
            return Outcome("stopped", str(e), self.filled_index)

    def _fill(self):
        missing = self.cal.missing(self.q.categories(), self.q.creators()) if self.cal else ["everything"]
        if missing:
            raise Stop("Calibrate first - I still need: " + ", ".join(missing) + ".")
        self.d.wait_modifiers_released()
        dialog = self._wait_dialog(self.s["dialog_timeout_s"])
        if not dialog:
            raise Stop("I can't see the Save to Roblox window. In Studio, right-click the item > Save to Roblox, then press Fill again.")
        if not self.d.studio_in_front():
            raise Stop("Studio isn't the window in front. Click on Studio, then press Fill again.")
        base_titles = self.d.window_titles()
        base_texts = self.d.dialog_texts(dialog)

        # Which item is this window for? Studio pre-fills the title with the item's name.
        self._click(dialog, self.cal.spots["title"], "title box")
        self.d.select_all()
        prefilled = self.d.copy_selected()
        idx = self.q.find(prefilled) if prefilled else None
        note = ""
        if idx is None:
            if self.auto.armed:
                raise Stop(f"I can't tell which item this window is for (it says \"{(prefilled or '')[:60]}\"). Auto-submit only works when the title matches an item in the list.")
            idx = self.q.current
            if idx is None or self.q.is_done(idx):
                idx = self.q.next_pending(0)
            if idx is None:
                raise Stop("Every item in the list is done. Load a new list from Studio.")
            note = f"\nI couldn't confirm the item from the window, so I used item {idx + 1}. Check it's the right one!"
        elif self.q.is_done(idx):
            if self.auto.armed:
                raise Stop(f"\"{self.q.items[idx].title}\" is already marked done. I won't submit it twice.")
            note = "\nThis item is already marked done - make sure you're not uploading it twice."
        item = self.q.items[idx]
        self.q.current = idx
        self.on_progress(f"Filling item {idx + 1} of {len(self.q.items)}: {item.title}")

        self._set_field(dialog, self.cal.spots["title"], "title box", item.title, base_titles, base_texts)
        self._set_field(dialog, self.cal.spots["description"], "description box", item.description, base_titles, base_texts)
        self._pick(dialog, self.cal.spots["category_dropdown"], self.cal.options["category"][item.category], f"\"{item.category}\" category", base_titles, base_texts)
        self._pick(dialog, self.cal.spots["creator_dropdown"], self.cal.options["creator"][item.creator], f"\"{item.creator}\" creator", base_titles, base_texts)
        self.filled_index = idx

        if not self.auto.armed:
            return Outcome(
                "review",
                f"Filled: {item.title}\nType: {item.category} - Creator: {item.creator}\n\nReview and click Submit.{note}\nAfter it's uploaded, open the next item and press Next.",
                idx,
            )
        return self._submit(dialog, idx, base_titles, base_texts)

    def _submit(self, dialog, idx, base_titles, base_texts):
        item = self.q.items[idx]
        self.on_progress(f"Auto-submit: clicking Submit for {item.title}")
        self._click(dialog, self.cal.spots["submit"], "Submit button")
        # From here the item counts as "filled": if anything stops us, Next marks it uploaded
        # once Noah has dealt with whatever Roblox showed.
        try:
            waited = 0.0
            while waited < self.s["after_submit_timeout_s"]:
                self._check()
                self.d.sleep(0.5)
                waited += 0.5
                still = self.d.find_dialog(self.cal)
                self._watch(still or dialog, base_titles, base_texts)
                if not still:
                    self.d.sleep(1.0)  # catch a confirmation popping up right after it closes
                    self._watch(dialog, base_titles, base_texts)
                    self.q.mark_done(idx)
                    self._save()
                    self.filled_index = None
                    self.q.current = self.q.next_pending(idx + 1)
                    left = self.q.remaining()
                    return Outcome(
                        "submitted",
                        f"Submitted: {item.title}\n{left} left. Open the next item's Save to Roblox window and press Next."
                        if left
                        else f"Submitted: {item.title}\nThat was the last one!",
                        idx,
                    )
            raise Stop("The Save to Roblox window is still open after Submit. Check it - I stopped.")
        except Stop as e:
            raise Stop(str(e) + "\nWhen it's sorted, press Next and I'll mark this item uploaded.")

    def next(self):
        """Noah says the current item is uploaded: mark it, then fill the next window when it opens."""
        try:
            self.d.wait_modifiers_released()
            if self.d.find_dialog(self.cal):
                raise Stop("The Save to Roblox window is still open. Submit it (or close it), then press Next.")
            if self.filled_index is not None:
                self.q.mark_done(self.filled_index)
                self._save()
                self.q.current = self.q.next_pending(self.filled_index + 1)
                self.filled_index = None
            if self.q.next_pending(0) is None:
                return Outcome("review", "All done - every item in the list is marked uploaded.")
            item = self.q.items[self.q.current] if self.q.current is not None else None
            self.on_progress(
                "Waiting for the next Save to Roblox window"
                + (f" (next up: {item.title})" if item else "")
                + " - open it in Studio."
            )
            if not self._wait_dialog(self.s["next_dialog_timeout_s"]):
                raise Stop("The next Save to Roblox window didn't open. Open it in Studio, then press Fill.")
            return self._fill()
        except Stop as e:
            return Outcome("stopped", str(e), self.filled_index)

    def skip(self):
        start = (self.q.current or 0) + 1
        self.q.current = self.q.next_pending(start)
        self.filled_index = None
        if self.q.current is None:
            return Outcome("review", "Nothing left to skip to.")
        return Outcome("review", f"Skipped. Next up: {self.q.items[self.q.current].title}", self.q.current)

    def _save(self):
        if self.progress_path:
            self.q.save_progress(self.progress_path)
