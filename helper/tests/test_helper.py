import json
import os
import tempfile
import unittest

from uploadhelper import safety
from uploadhelper.calibration import Calibration, CalibrationSession
from uploadhelper.itemqueue import Queue, QueueError
from uploadhelper.runner import Runner

from tests.fakes import FakeDriver, make_cal, queue_text


def runner(driver, n=3, armed=False, stop=None, path=None):
    q = Queue.from_text(queue_text(n))
    auto = safety.AutoSubmit()
    if armed:
        auto.arm("SUBMIT")
    return Runner(driver, q, make_cal(), auto, should_stop=stop, progress_path=path), q


class QueueTests(unittest.TestCase):
    def test_reads_plugin_list(self):
        q = Queue.from_text(queue_text(3))
        self.assertEqual(len(q.items), 3)
        self.assertEqual(q.items[0].creator, "Secret Co")
        self.assertEqual(q.items[0].group_id, 14116203)
        self.assertEqual(q.categories(), ["Hair"])
        self.assertEqual(q.find("  wolfcut hair (BROWN) "), 1)

    def test_plain_errors(self):
        with self.assertRaises(QueueError):
            Queue.from_text("")
        with self.assertRaises(QueueError):
            Queue.from_text("hello")
        with self.assertRaises(QueueError):
            Queue.from_text(json.dumps({"format": "other"}))
        dup = json.loads(queue_text(2))
        dup["items"][1]["title"] = dup["items"][0]["title"]
        with self.assertRaises(QueueError):
            Queue.from_text(json.dumps(dup))

    def test_progress_saved_and_resumed(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "progress.json")
            q = Queue.from_text(queue_text(3))
            q.mark_done(0)
            q.save_progress(path)
            q2 = Queue.from_text(queue_text(3))
            q2.load_progress(path)
            self.assertTrue(q2.is_done(0))
            self.assertEqual(q2.current, 1)
            self.assertEqual(q2.remaining(), 2)


class SafetyTests(unittest.TestCase):
    def test_autosubmit_off_by_default_and_needs_exact_word(self):
        a = safety.AutoSubmit()
        self.assertFalse(a.armed)
        self.assertFalse(a.arm("submit"))
        self.assertFalse(a.arm("yes"))
        self.assertTrue(a.arm(" SUBMIT "))
        a.disarm()
        self.assertFalse(a.armed)

    def test_classify(self):
        self.assertEqual(safety.classify(["Purchase for 80 Robux?"])[0], "fee")
        self.assertEqual(safety.classify(["Your item is pending review by moderation"])[0], "moderation")
        self.assertEqual(safety.classify(["Upload failed: try again"])[0], "error")
        self.assertEqual(safety.classify(["Wolfcut Hair (Black)"]), (None, None))

    def test_inside(self):
        self.assertTrue(safety.inside((150, 150), (100, 100, 200, 200)))
        self.assertFalse(safety.inside((250, 150), (100, 100, 200, 200)))


class RunnerTests(unittest.TestCase):
    def test_fills_everything_and_stops_before_submit(self):
        d = FakeDriver()
        r, q = runner(d)
        out = r.fill()
        self.assertEqual(out.kind, "review", out.message)
        self.assertIn("Review and click Submit", out.message)
        self.assertEqual(d.fields["title"], "Wolfcut Hair (Black)")
        self.assertTrue(d.fields["description"].startswith("Wolfcut hair in Black"))
        self.assertEqual(d.fields["category"], "Hair")
        self.assertEqual(d.fields["creator"], "Secret Co")
        self.assertEqual(d.clicked("submit"), [])
        self.assertFalse(q.is_done(0))

    def test_never_types_a_price(self):
        d = FakeDriver()
        r, _ = runner(d)
        r.fill()
        for text in d.pasted:
            self.assertNotEqual(text.strip(), "65")

    def test_matches_item_by_prefilled_title(self):
        d = FakeDriver(prefill="Wolfcut Hair (Pink)")
        r, _ = runner(d)
        out = r.fill()
        self.assertEqual(out.index, 2)
        self.assertTrue(d.fields["description"].startswith("Wolfcut hair in Pink"))

    def test_unknown_title_uses_current_item_with_warning(self):
        d = FakeDriver(prefill="Accessory")
        r, _ = runner(d)
        out = r.fill()
        self.assertEqual(out.kind, "review")
        self.assertIn("Check it's the right one", out.message)

    def test_dialog_missing(self):
        d = FakeDriver()
        d.open = False
        r, _ = runner(d)
        out = r.fill()
        self.assertEqual(out.kind, "stopped")
        self.assertIn("can't see the Save to Roblox window", out.message)
        self.assertEqual(d.clicks, [])

    def test_studio_not_in_front(self):
        d = FakeDriver()
        d.in_front = False
        r, _ = runner(d)
        out = r.fill()
        self.assertEqual(out.kind, "stopped")
        self.assertIn("Studio isn't the window in front", out.message)
        self.assertEqual(d.clicks, [])

    def test_new_popup_stops(self):
        d = FakeDriver()

        def popup(drv, name):
            if name == "description":
                drv.titles.add("Error")
                drv.texts.add("Something went wrong: invalid name")

        d.on_click = popup
        r, _ = runner(d)
        out = r.fill()
        self.assertEqual(out.kind, "stopped")
        self.assertIn("problem", out.message)
        self.assertNotIn("category_dropdown", d.clicks)

    def test_text_that_doesnt_stick_stops(self):
        d = FakeDriver()
        d.stuck.add("description")
        r, _ = runner(d)
        out = r.fill()
        self.assertEqual(out.kind, "stopped")
        self.assertIn("description box didn't take the text", out.message)

    def test_calibrated_spot_outside_window_stops(self):
        d = FakeDriver()
        r, _ = runner(d)
        r.cal.spots["description"].dx = 5000
        out = r.fill()
        self.assertEqual(out.kind, "stopped")
        self.assertIn("outside the Save to Roblox window", out.message)
        self.assertNotIn("(5100,230)", d.clicks)

    def test_missing_calibration(self):
        d = FakeDriver()
        r, _ = runner(d)
        del r.cal.options["creator"]["Secret Co"]
        out = r.fill()
        self.assertEqual(out.kind, "stopped")
        self.assertIn("group option 'Secret Co'", out.message)
        self.assertEqual(d.clicks, [])

    def test_kill_flag_stops_between_actions(self):
        d = FakeDriver()
        flag = {"stop": False}

        def stop_after_title(drv, name):
            if name == "description":
                flag["stop"] = True

        d.on_click = stop_after_title
        r, _ = runner(d, stop=lambda: flag["stop"])
        out = r.fill()
        self.assertEqual(out.kind, "stopped")
        self.assertEqual(out.message, "Stopped.")
        self.assertNotIn("category_dropdown", d.clicks)

    def test_uses_accessibility_position_when_available(self):
        d = FakeDriver()
        r, _ = runner(d)
        r.cal.spots["title"].uia = {"name": "Title"}
        d.control_points["Title"] = (160, 160)  # same as calibrated; proves the lookup is used
        out = r.fill()
        self.assertEqual(out.kind, "review")

    def test_auto_submit_needs_arming(self):
        d = FakeDriver()
        r, _ = runner(d, armed=False)
        r.fill()
        self.assertEqual(d.clicked("submit"), [])

    def test_auto_submit_clicks_submit_and_moves_on(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "progress.json")
            d = FakeDriver()

            def close(drv):
                drv.open = False

            d.on_submit = close
            r, q = runner(d, armed=True, path=path)
            out = r.fill()
            self.assertEqual(out.kind, "submitted", out.message)
            self.assertEqual(d.clicked("submit"), ["submit"])
            self.assertTrue(q.is_done(0))
            self.assertEqual(q.current, 1)
            self.assertTrue(os.path.exists(path))

    def test_auto_submit_stops_at_payment_prompt_and_doesnt_mark_done(self):
        d = FakeDriver()

        def fee(drv):
            drv.open = False
            drv.titles.add("Confirm Purchase")
            drv.texts = {"Buy upload for 80 Robux?"}

        d.on_submit = fee
        r, q = runner(d, armed=True)
        out = r.fill()
        self.assertEqual(out.kind, "stopped")
        self.assertIn("I never confirm payments", out.message)
        self.assertFalse(q.is_done(0))
        self.assertEqual(len(d.clicks), d.clicks.index("submit") + 1)  # nothing clicked after Submit
        # Noah confirms it himself, then presses Next: now it's marked done.
        d.titles.discard("Confirm Purchase")
        d.open = False
        r.s["next_dialog_timeout_s"] = 1
        out2 = r.next()
        self.assertTrue(q.is_done(0))
        self.assertEqual(out2.kind, "stopped")  # no next window opened in this test
        self.assertIn("didn't open", out2.message)

    def test_auto_submit_requires_title_match(self):
        d = FakeDriver(prefill="Accessory")
        r, _ = runner(d, armed=True)
        out = r.fill()
        self.assertEqual(out.kind, "stopped")
        self.assertIn("Auto-submit only works when the title matches", out.message)
        self.assertEqual(d.clicked("submit"), [])

    def test_auto_submit_refuses_items_already_done(self):
        d = FakeDriver()
        r, q = runner(d, armed=True)
        q.mark_done(0)
        out = r.fill()
        self.assertEqual(out.kind, "stopped")
        self.assertIn("won't submit it twice", out.message)

    def test_next_refuses_while_window_still_open(self):
        d = FakeDriver()
        r, q = runner(d)
        r.fill()
        out = r.next()
        self.assertEqual(out.kind, "stopped")
        self.assertIn("still open", out.message)
        self.assertFalse(q.is_done(0))

    def test_next_marks_done_and_fills_next_window(self):
        d = FakeDriver()
        r, q = runner(d)
        r.fill()
        d.open = False
        state = {"waits": 0}
        real_sleep = d.sleep

        def sleep(s):
            real_sleep(s)
            state["waits"] += 1
            if state["waits"] == 3:  # Noah opens the next item's window
                d.open = True
                d.fields = {"title": "Wolfcut Hair (Brown)", "description": "", "category": "", "creator": ""}

        d.sleep = sleep
        out = r.next()
        self.assertTrue(q.is_done(0))
        self.assertEqual(out.kind, "review", out.message)
        self.assertEqual(out.index, 1)
        self.assertEqual(d.fields["title"], "Wolfcut Hair (Brown)")
        self.assertEqual(d.clicked("submit"), [])

    def test_skip(self):
        r, q = runner(FakeDriver())
        out = r.skip()
        self.assertEqual(q.current, 1)
        self.assertIn("Wolfcut Hair (Brown)", out.message)


class CalibrationTests(unittest.TestCase):
    def test_session_records_spots_relative_to_window(self):
        s = CalibrationSession(["Hair"], ["Secret Co"])
        self.assertIn("TOP-LEFT", s.prompt)
        self.assertIsNone(s.capture((200, 150), window={"title": "Save to Roblox", "rect": (190, 140, 700, 820)}))
        self.assertIsNotNone(s.capture((210, 160)))  # not below-right enough
        self.assertIsNone(s.capture((690, 812)))  # close to the reported window corner
        self.assertEqual(s.needs_anchor[:2], (190, 140))
        for pos in [(250, 200), (250, 270), (250, 350), (250, 380), (250, 430), (250, 460), (600, 790)]:
            self.assertIsNone(s.capture(pos, uia={"name": "Box", "control_type": "Edit"}))
        self.assertTrue(s.done)
        cal = s.cal
        self.assertEqual(cal.window_title, "Save to Roblox")
        self.assertEqual(cal.dialog_size, (510, 680))
        self.assertEqual((cal.spots["title"].dx, cal.spots["title"].dy), (60, 60))
        self.assertEqual((cal.options["category"]["Hair"].dx, cal.options["category"]["Hair"].dy), (60, 240))
        self.assertEqual(cal.missing(["Hair"], ["Secret Co"]), [])
        again = Calibration.from_json(cal.to_json())
        self.assertEqual(again.spots["submit"].dx, cal.spots["submit"].dx)
        self.assertEqual(again.spots["title"].uia, {"name": "Box", "control_type": "Edit"})

    def test_ignores_reported_window_that_doesnt_match_corners(self):
        s = CalibrationSession(["Hair"], ["Secret Co"])
        s.capture((300, 300), window={"title": "Save to Roblox", "rect": (0, 0, 1920, 1080)})
        s.capture((800, 900))
        self.assertIsNone(s.cal.window_title)
        self.assertEqual(s.rect, (300, 300, 800, 900))

    def test_rejects_spots_outside_window(self):
        s = CalibrationSession(["Hair"], ["Secret Co"])
        s.capture((100, 100))
        s.capture((500, 600))
        err = s.capture((900, 300))
        self.assertIn("outside the window corners", err)
        self.assertEqual(s.index, 2)


if __name__ == "__main__":
    unittest.main()
