"""Drives the built app in docs/ with Microsoft Edge and a fake clock.

    py -m pip install playwright
    .\\build.ps1
    py tests/browser_test.py
"""
import concurrent.futures
import datetime
import functools
import http.server
import json
import pathlib
import sys
import threading
import traceback

from playwright.sync_api import sync_playwright

DOCS = pathlib.Path(__file__).resolve().parent.parent / "docs"
NOON = datetime.datetime(2026, 12, 26, 12, 0)
SAVED = "JSON.parse(localStorage.getItem('fstrength.v1'))"

# Records every beep, sentence and speaker change. `tap` is true for what
# happens inside a click, the only place iOS lets sound and speech begin.
SPY = """
window.heard = []; window.tap = false;
const note = (kind, value) => heard.push({kind, value, tap});
const start = OscillatorNode.prototype.start;
OscillatorNode.prototype.start = function (t) { note("beep", Math.round(this.frequency.value)); return start.call(this, t); };
const suspend = AudioContext.prototype.suspend;
AudioContext.prototype.suspend = function () { note("speaker", "suspended"); return suspend.call(this); };
speechSynthesis.speak = (words) => note("say", words.text);
let type = "auto";
Object.defineProperty(navigator, "audioSession", {value: {get type() { return type; }, set type(t) { type = t; note("speaker", t); }}});
addEventListener("click", () => { tap = true; }, true);
addEventListener("click", () => { tap = false; });
"""


def log(minutes_ago, holds=20):
    at = NOON - datetime.timedelta(minutes=minutes_ago)
    return dict(started=at.timestamp() - 590, ended=at.timestamp(), day=(at.date() - datetime.date(1970, 1, 1)).days,
                minute=at.hour * 60 + at.minute, holds=holds, planned=20, feel="Light")


def data(logs=(), **settings):
    """What the app saves. By default a short session: four rounds of 5 s holds."""
    base = dict(hands="One_At_A_Time", hold_s=5, rest_s=20, minutes=2, load_percent=40, sound=True, voice=True, override_silent=True)
    grips = [dict(style=s, edge_mm=17, max_one_kg=0, max_both_kg=0, enabled=True) for s in ("Half_Crimp", "Full_Crimp")]
    return dict(version=1, settings={**base, **settings}, grips=grips, logs=list(logs), saved=dict(saved_at=0, started=0, index=0, elapsed=0, done=[]))


class App:
    def __init__(self, browser, url, saved=None):
        self.context = browser.new_context(viewport=dict(width=390, height=800), service_workers="block")
        self.page = self.open(url, saved)

    def open(self, url, saved=None):
        page = self.context.new_page()
        page.set_default_timeout(5000)
        page.add_init_script(SPY)
        page.clock.install(time=NOON)
        page.goto(url)
        page.wait_for_selector("header button, .run")
        if saved is not None:
            page.evaluate("text => localStorage.setItem('fstrength.v1', text)", saved if isinstance(saved, str) else json.dumps(saved))
            page.reload()
            page.wait_for_selector("header button, .run")
        return page

    def run(self, seconds):
        self.page.clock.run_for(int(seconds * 1000))

    def tap(self, text):
        self.page.get_by_role("button", name=text, exact=True).first.click()

    def hide(self):
        self.page.evaluate("Object.defineProperty(document, 'hidden', {value: true, configurable: true}); document.dispatchEvent(new Event('visibilitychange'))")

    def saved(self):
        return self.page.evaluate(SAVED)

    def text(self):
        return self.page.inner_text("#app")

    def grip(self):
        return self.page.inner_text(".grip").replace("\xa0", " ")  # "10 kg" never wraps

    def heard(self, kind):
        return [h for h in self.page.evaluate("heard") if h["kind"] == kind]

    def said(self):
        return [h["value"] for h in self.heard("say")]


def session_with_a_skipped_hold_ends_audibly(new):
    app = new(data())
    app.page.click(".start")
    app.tap("Skip")
    app.tap("Skip")
    app.run(110)
    assert "Session done" in app.text() and "7 of 8 holds" in app.text(), app.text()
    assert app.heard("beep")[-1]["value"] == 784 and app.said()[-1] == "Session done."


def ending_by_hand_says_so(new):
    app = new(data())
    app.page.click(".start")
    app.run(20)
    app.tap("Pause")
    app.tap("End session")
    assert "Ended early" in app.text() and "Session done." not in app.said()


def session_ended_late_is_logged_at_its_last_hold(new):
    app = new(data())
    app.page.click(".start")
    app.run(20)
    app.hide()
    app.page.clock.fast_forward(11 * 3600 * 1000)
    app.tap("End session")
    entry = app.saved()["logs"][0]
    assert entry["minute"] == 12 * 60 and abs(entry["ended"] - NOON.timestamp() - 15) < 2, entry
    assert "ready again now" in app.text(), app.text()


def abandoned_session_is_logged_on_the_next_start(new):
    app = new(data())
    app.page.click(".start")
    app.run(40)
    app.hide()
    app.page.clock.fast_forward(45 * 60 * 1000)
    app.page.reload()
    app.page.wait_for_selector(".start")
    logs = app.saved()["logs"]
    assert len(logs) == 1 and logs[0]["holds"] == 3 and logs[0]["minute"] == 12 * 60, logs
    app.page.reload()
    app.page.wait_for_selector(".start")
    assert len(app.saved()["logs"]) == 1


def crash_while_running_keeps_completed_holds(new):
    app = new(data())
    app.page.click(".start")
    app.run(20)
    app.tap("Pause")
    app.tap("Resume")
    app.run(20)
    kept = app.saved()  # exactly what is on disk if the phone dies here
    after = new(kept)
    assert "Paused" in after.text(), after.text()
    after.tap("End session")
    assert after.saved()["logs"][0]["holds"] == 3, after.saved()["logs"]


def resuming_speaks_inside_the_tap(new):
    app = new(data())
    app.page.click(".start")
    app.run(12)
    app.hide()
    app.page.reload()
    app.page.wait_for_selector(".run")
    app.tap("Resume")
    assert app.heard("say") == [dict(kind="say", value="Left hand, Half crimp.", tap=True)], app.heard("say")


def changed_grip_is_named_even_in_a_short_rest(new):
    app = new(data())
    app.page.click(".start")
    app.run(45)
    assert app.said()[:4] == ["Get ready. Left hand, Half crimp.", "Right hand", "Left hand, Full crimp.", "Right hand"], app.said()


def tap_after_typing_a_number_works(new):
    app = new(data())
    app.tap("Setup")
    app.page.click(".name >> nth=0")
    app.page.get_by_label("Your max, one hand").click()
    app.page.keyboard.type("45")
    app.page.get_by_role("button", name="More").nth(1).click(delay=120)
    assert app.saved()["grips"][0]["max_one_kg"] == 46, app.saved()["grips"][0]
    app.page.get_by_label("Your max, one hand").fill("50")
    app.page.get_by_role("button", name="Done").click(delay=120)
    assert app.saved()["grips"][0]["max_one_kg"] == 50
    assert app.page.get_attribute("html", "data-screen") == "home"


def max_belongs_to_one_way_of_hanging(new):
    app = new(data(hands="Both"))
    app.tap("Setup")
    app.page.click(".name >> nth=0")
    app.page.get_by_label("Your max, both hands").fill("90")
    app.page.keyboard.press("Enter")
    app.page.wait_for_selector("text=about 36 kg")
    app.tap("One at a time")
    assert "about" not in app.page.inner_text(".edit"), app.page.inner_text(".edit")
    app.tap("Both")
    assert "about 36 kg" in app.page.inner_text(".edit")


def weights_mode_uses_kilos(new):
    app = new(data())
    app.tap("Setup")
    app.tap("Weights")
    assert "share of your max" not in app.text() and "no weight set" in app.text()
    for grip, typed in enumerate(("12,5", "10")):  # a comma, as on a Polish keyboard
        app.page.click(f".name >> nth={grip}")
        app.page.get_by_label("Weight, one hand").fill(typed)
        app.page.keyboard.press("Enter")
        app.page.wait_for_timeout(100)
    app.page.get_by_role("button", name="More").nth(1).click()
    assert [g["weight_one_kg"] for g in app.saved()["grips"]] == [12.5, 10.5], app.saved()["grips"]
    app.tap("Both")
    assert "12.5 kg" not in app.page.inner_text(".edit")
    app.tap("One at a time")
    app.page.get_by_role("button", name="Done").click()
    assert "17 mm, 12.5 kg" in app.text(), app.text()

    app.page.click(".start")
    assert "12.5 kg" in app.grip() and "Change" not in app.grip(), app.grip()
    app.run(17)
    assert "12.5 kg" in app.grip() and "Change" not in app.grip(), app.grip()
    app.run(12)
    assert "Change to 10.5 kg" in app.grip(), app.grip()
    assert app.said()[:3] == ["Get ready. Left hand, Half crimp, 12.5 kilos.", "Right hand", "Left hand, Full crimp, 10.5 kilos."], app.said()


def three_grips():
    saved = data()
    saved["grips"].append({**saved["grips"][0], "style": "Pinch"})
    return saved


def order(app):
    """The grips as saved and as shown, which should agree."""
    saved = [g["style"].replace("_", " ").capitalize() for g in app.saved()["grips"]]
    shown = app.page.locator(".name b").all_inner_texts()
    assert saved == shown, (saved, shown)
    return [name.split()[0] for name in shown]


def middle(locator):
    box = locator.bounding_box()
    return box["x"] + box["width"] / 2, box["y"] + box["height"] / 2


def dragging_reorders_grips(new):
    app = new(three_grips())
    app.tap("Setup")
    mouse, handles, rows = app.page.mouse, app.page.locator(".handle"), app.page.locator(".row")
    app.page.click(".name >> nth=0")
    app.page.get_by_label("Your max, one hand").fill("45")  # not confirmed: it must survive the drag

    x, y = middle(handles.nth(0))
    mouse.move(x, y)
    mouse.down()
    assert app.page.locator(".editor").is_hidden()
    mouse.move(x, y + 30)
    mouse.move(x, middle(rows.nth(2))[1] + 10, steps=5)
    assert app.saved()["grips"][0]["style"] == "Half_Crimp"
    mouse.up()
    assert order(app) == ["Full", "Pinch", "Half"], order(app)
    assert app.saved()["grips"][2]["max_one_kg"] == 45, app.saved()["grips"]
    assert app.page.locator(".edit li").nth(2).locator(".editor").is_visible()

    x, y = middle(handles.nth(1))
    mouse.move(x, y)
    mouse.down()
    mouse.move(x, y - 20)  # not far enough
    mouse.up()
    assert order(app) == ["Full", "Pinch", "Half"], order(app)
    mouse.down()
    mouse.move(x, 0, steps=5)  # beyond the list
    mouse.up()
    assert order(app) == ["Pinch", "Full", "Half"], order(app)
    assert app.page.locator(".lifted").count() == 0

    app.page.get_by_role("button", name="Done").click()
    app.page.click(".start")
    assert "Pinch" in app.grip(), app.grip()


def dragging_by_touch_scrolls_a_long_list(new):
    saved = data()
    saved["grips"] = [{**saved["grips"][0], "edge_mm": mm} for mm in range(1, 13)]
    app = new(saved)
    app.tap("Setup")
    depths = lambda: [g["edge_mm"] for g in app.saved()["grips"]]
    touch = app.context.new_cdp_session(app.page)
    send = lambda kind, *at: touch.send("Input.dispatchTouchEvent", dict(type=kind, touchPoints=[dict(x=at[0], y=at[1])] if at else []))

    x, y = middle(app.page.locator(".handle").first)
    send("touchStart", x, y)
    for to in range(int(y), 780, 40):
        send("touchMove", x, to)
    send("touchMove", x, 780)
    app.page.wait_for_function("document.querySelector('.edit').getBoundingClientRect().bottom < innerHeight - 70")
    assert app.page.evaluate("scrollY") > 0
    send("touchEnd")
    assert depths() == [*range(2, 13), 1], depths()


def arrow_keys_move_a_grip(new):
    app = new(three_grips())
    app.tap("Setup")
    app.page.locator(".handle").nth(0).focus()
    for key in ("ArrowUp", "ArrowDown", "ArrowDown", "ArrowDown"):
        app.page.keyboard.press(key)
    assert order(app) == ["Full", "Pinch", "Half"], order(app)
    assert app.page.evaluate("document.activeElement.ariaLabel") == "Move Half crimp, 3 of 3"


def drag_is_dropped_when_another_tab_changes_the_grips(new):
    app = new(three_grips())
    app.tap("Setup")
    fewer = data()
    x, y = middle(app.page.locator(".handle").nth(0))
    app.page.mouse.move(x, y)
    app.page.mouse.down()
    app.page.mouse.move(x, y + 160, steps=5)
    app.page.evaluate("text => localStorage.setItem('fstrength.v1', text)", json.dumps(fewer))
    app.page.mouse.up()
    assert order(app) == ["Half", "Full"], order(app)
    app.page.mouse.move(x, y)
    app.page.mouse.down()
    app.page.mouse.move(x, y + 80, steps=5)
    app.page.mouse.up()
    assert order(app) == ["Full", "Half"], order(app)


def equipment_switch_keeps_both_loads(new):
    saved = data(equipment="Weights")
    saved["grips"][0].update(max_one_kg=45, weight_one_kg=15)
    app = new(saved)
    assert "17 mm, 15 kg" in app.text()
    app.tap("Setup")
    app.tap("Hangboard")
    assert "about 18 kg" in app.text() and "share of your max" in app.text()
    app.tap("Weights")
    assert "17 mm, 15 kg" in app.text()


def huge_and_silly_numbers_are_harmless(new):
    app = new(data(equipment="Weights"))
    app.tap("Setup")
    app.page.click(".name >> nth=0")
    for label, typed, field, kept in (("Edge depth", "99999999999999", "edge_mm", 120), ("Weight, one hand", "1e300", "weight_one_kg", 250),
                                      ("Weight, one hand", "abc", "weight_one_kg", 0), ("Weight, one hand", "-5", "weight_one_kg", 0)):
        app.page.get_by_label(label).fill(typed)
        app.page.keyboard.press("Enter")
        app.page.wait_for_timeout(100)
        assert app.saved()["grips"][0][field] == kept, (typed, app.saved()["grips"][0])


def older_sessions_stay_open(new):
    app = new(data([log(1440 * n) for n in range(12, 0, -1)]))
    app.page.click("summary")
    app.run(130)
    is_open = "document.querySelector('details').open"
    assert app.page.evaluate(is_open)
    app.page.locator("details button").first.click()
    assert app.page.evaluate(is_open)
    box = app.page.locator(".toast").bounding_box()
    assert box["y"] + box["height"] <= 800, box


def old_tab_does_not_erase_new_sessions(new):
    app = new(data())
    other = app.open(app.page.url)
    app.page.evaluate("text => localStorage.setItem('fstrength.v1', text)", json.dumps(data([log(600)])))
    other.get_by_role("button", name="Setup").click()
    other.locator(".field .switch").first.click()
    kept = other.evaluate(SAVED)
    assert len(kept["logs"]) == 1 and kept["settings"]["sound"] is False, kept


def grip_removed_in_another_tab_does_not_break_a_session(new):
    app = new(data())
    app.page.click(".start")
    app.run(5)
    fewer = data()
    fewer["grips"] = fewer["grips"][:1]
    app.page.evaluate("text => localStorage.setItem('fstrength.v1', text)", json.dumps(fewer))
    app.run(105)
    assert "8 of 8 holds" in app.text(), app.text()


def unreadable_data_is_kept(new):
    for bad in ("{broken", json.dumps({**data([log(600)]), "version": 2})):
        app = new(bad)
        assert "could not be read" in app.text()
        app.page.reload()
        app.tap("Setup")
        app.page.locator(".field .switch").first.click()
        copies = app.page.evaluate("Object.keys(localStorage).filter(k => k.startsWith('fstrength.unreadable.')).map(k => localStorage.getItem(k))")
        assert copies == [bad], copies


def double_tap_deletes_one_and_undo_brings_all_back(new):
    logs = [log(1440 * n) for n in range(5, 0, -1)]
    logs[3]["loads"] = [dict(style="Half_Crimp", edge_mm=17, kg=12.5, holds=20)]
    app = new(data(logs))
    button = app.page.locator(".logs button").nth(1)
    button.scroll_into_view_if_needed()
    button.dblclick(no_wait_after=True)
    assert len(app.saved()["logs"]) == 4, len(app.saved()["logs"])
    app.run(1)
    app.page.locator(".logs button").first.click()
    assert len(app.saved()["logs"]) == 3 and "2 sessions deleted" in app.text()
    app.run(1)
    app.tap("Undo")
    back = app.saved()["logs"]
    # Saving adds the fields that older data does not have.
    assert [{key: b[key] for key in l} for b, l in zip(back, logs, strict=True)] == logs, back


def speaker_is_given_back(new):
    app = new(data())
    app.tap("Setup")
    app.tap("Test cues")
    app.run(5)
    assert [h["value"] for h in app.heard("speaker")] == ["playback", "suspended", "auto"], app.heard("speaker")
    app.page.get_by_role("button", name="Done").click()
    app.page.click(".start")
    app.run(110)
    assert "Session done" in app.text()
    assert [h["value"] for h in app.heard("speaker")][-3:] == ["playback", "suspended", "auto"]


def redone_and_skipped_hold_does_not_count(new):
    app = new(data())
    app.page.click(".start")
    app.run(16)
    app.tap("Back")
    app.tap("Skip")
    app.tap("Pause")
    app.tap("End session")
    assert app.saved()["logs"] == [] and app.page.get_attribute("html", "data-screen") == "home"


def strong(equipment="Hangboard", limit=80, bodyweight_kg=70, logs=(), **settings):
    """Someone who knows their max on a 20 mm half crimp: both hands on a hangboard, else per hand."""
    saved = data(logs, equipment=equipment, bodyweight_kg=bodyweight_kg, **settings)
    saved["grips"][0].update(edge_mm=20, **{"max_both_kg" if equipment == "Hangboard" or settings.get("hands") == "Both" else "max_one_kg": limit})
    return saved


def test_log(days_ago, kg, held=4, tries=5, **fields):
    entry = log(1440 * days_ago, held)
    entry.update(kind="Test", planned=tries, equipment="Hangboard", hands="Both", bodyweight_kg=70, feel="Unrated",
                 loads=[dict(style="Half_Crimp", edge_mm=20, kg=kg, holds=held)], **fields)
    return entry


def words(app):
    return app.text().replace("\xa0", " ")


def try_once(app, held, seconds=17.2):
    """Runs one try to its end and answers."""
    app.page.click(".start")
    app.run(seconds)
    assert "Did you hold it?" in app.text(), app.text()
    app.tap("Yes" if held else "No")


def max_test_from_nothing_on_a_hangboard(new):
    app = new(data())
    app.page.get_by_role("button", name="Test your max").click()
    assert "Enter your bodyweight to start" in app.text() and app.page.locator(".start").count() == 0
    app.page.get_by_label("Your weight").fill("70,5")
    app.page.keyboard.press("Enter")
    app.page.wait_for_selector(".start")
    assert "First try: Bodyweight only" in words(app), words(app)
    app.page.click(".start")
    assert "Try 1 of up to 8" in app.text() and "Bodyweight only" in app.grip() and "Both hands" in app.grip(), app.text()
    assert app.said() == ["Get ready. Both hands, Half crimp, bodyweight only."], app.said()
    assert app.heard("say")[0]["tap"]
    app.run(17.2)
    app.tap("Yes")
    assert "Next try" in app.text() and "Add 5 kg" in words(app), words(app)
    try_once(app, False)
    assert "Add 2.5 kg" in words(app) and "Finish with 70.5 kg" in words(app), words(app)
    try_once(app, True)
    try_once(app, False)
    try_once(app, True)  # 73.5 held and 74 not: nothing left to find out
    kept = app.saved()
    assert kept["logs"][0]["kind"] == "Test" and kept["test"]["started"] == 0, kept
    assert kept["logs"][0]["loads"][0]["kg"] == 73.5 and kept["grips"][0]["max_both_kg"] == 73.5, kept
    assert "Your max" in app.text() and "73.5 kg" in words(app) and "104% of your bodyweight" in app.text(), words(app)


def test_rest_counts_down_and_calls_out(new):
    app = new(strong())
    app.page.get_by_role("button", name="Test your max").click()
    app.page.click(".start")
    assert "Take off 10 kg" in app.grip(), app.grip()
    app.run(17.2)
    app.tap("Yes")
    app.run(30)
    left = app.page.inner_text("#rest")
    assert left in ("1:29", "1:30", "1:31"), left
    assert "Rest is over." not in app.said()
    app.run(95)
    assert "Ready" in app.text() and app.said()[-1] == "Rest is over.", (app.text(), app.said())
    assert app.page.locator(".start.soft").count() == 0


def test_survives_closing_the_app(new):
    app = new(strong())
    app.page.get_by_role("button", name="Test your max").click()
    try_once(app, True)
    app.page.click(".start")
    app.run(5)
    app.hide()
    app.page.reload()
    app.page.wait_for_selector(".start")
    assert "You held 60 kg" in words(app) and "Next try" in app.text(), words(app)
    # Left for hours, it goes into the history, and the higher max stays.
    app.page.clock.fast_forward(3 * 3600 * 1000)
    app.page.reload()
    app.page.wait_for_selector(".pair")
    kept = app.saved()
    assert len(kept["logs"]) == 1 and kept["logs"][0]["minute"] == 12 * 60 and kept["test"]["started"] == 0, kept["logs"]
    assert kept["grips"][0]["max_both_kg"] == 80


def stopping_a_test_early_keeps_the_max(new):
    app = new(strong())
    app.page.get_by_role("button", name="Test your max").click()
    try_once(app, True)
    app.page.get_by_role("button", name="Finish with").click()
    assert "your max stays at 80 kg" in words(app), words(app)
    assert app.saved()["grips"][0]["max_both_kg"] == 80


def test_with_nothing_held_leaves_no_trace(new):
    app = new(strong())
    app.page.get_by_role("button", name="Test your max").click()
    try_once(app, False)
    assert "That was too heavy" in app.text() and "Take off 15 kg" in words(app), words(app)
    app.tap("Stop the test")
    kept = app.saved()
    assert kept["logs"] == [] and kept["test"]["started"] == 0 and app.page.get_attribute("html", "data-screen") == "home"


def test_with_weights_works_one_hand_at_a_time(new):
    app = new(strong("Weights", 40))
    app.page.get_by_role("button", name="Test your max").click()
    app.page.click(".start")
    assert "30 kg" in app.grip() and "Left hand" in app.grip()
    app.run(20)
    assert "Right hand" in app.grip()
    app.run(14.2)
    assert "with each hand" in app.text(), app.text()
    app.tap("Yes")
    try_once(app, False, 34.2)
    app.page.get_by_label("Weight for this try").fill("31,5")
    app.page.keyboard.press("Enter")
    app.page.wait_for_timeout(100)
    try_once(app, True, 34.2)
    app.page.get_by_role("button", name="Finish with").click()
    assert app.saved()["grips"][0]["max_one_kg"] == 31.5, app.saved()["grips"][0]
    app.tap("Use this")
    assert app.saved()["grips"][0]["weight_one_kg"] == 12.5 and "In use" in app.text(), app.saved()["grips"][0]


def next_try_stays_within_reach(new):
    app = new(strong())
    app.page.get_by_role("button", name="Test your max").click()
    try_once(app, True)  # 60 kg, that is 10 kg off
    for typed, kept in (("90", 65), ("-40", 60.5)):
        app.page.get_by_label("Added weight").fill(typed)
        app.page.keyboard.press("Enter")
        app.page.wait_for_timeout(100)
        assert app.saved()["test"]["kg"] == kept, (typed, app.saved()["test"])


def heavy_session_from_start_to_history(new):
    app = new(strong())
    app.page.get_by_role("button", name="Heavy hangs").click()
    assert "Take off 2 kg" in words(app) and "85% of your max of 80 kg" in words(app), words(app)
    app.tap("90%")
    assert "Add 2 kg" in words(app), words(app)
    app.page.click(".start")
    assert "Round 1 of 6" in app.text() and "Add 2 kg" in app.grip(), app.text()
    app.run(25)
    assert app.page.inner_text("#count") in ("115", "116"), app.page.inner_text("#count")
    box = app.page.locator("#count").evaluate("el => { const r = document.createRange(); r.selectNodeContents(el); return [r.getBoundingClientRect().left, r.getBoundingClientRect().right]; }")
    assert box[0] >= 0 and box[1] <= 390, box
    app.run(106)
    assert app.said()[-1] == "10 seconds.", app.said()
    app.run(560)
    assert "6 of 6 holds" in app.text() and "two days" in app.text(), app.text()
    app.tap("I could do more")
    assert "Go up to 95% next time" in app.text(), app.text()
    entry = app.saved()["logs"][0]
    assert entry["kind"] == "Heavy" and entry["loads"][0]["kg"] == 72 and entry["bodyweight_kg"] == 70, entry
    app.page.click(".start")
    assert "Heavy: 6 of 6 holds at 72 kg, could do more" in words(app), words(app)
    assert "Ready 28 Dec at 12:11" in words(app), words(app)
    app.page.get_by_role("button", name="Heavy hangs").click()
    assert "Start anyway" in app.text() and "still recovering" in app.text()


def interrupted_heavy_session_resumes(new):
    app = new(strong())
    app.page.get_by_role("button", name="Heavy hangs").click()
    app.page.click(".start")
    app.run(30)
    app.hide()
    app.page.reload()
    app.page.wait_for_selector(".run")
    assert "Round 2 of 6" in app.text() and "Take off 2 kg" in app.grip(), app.text()
    app.tap("End session")
    assert app.saved()["logs"][0]["kind"] == "Heavy" and app.saved()["logs"][0]["holds"] == 1


def heavy_hangs_wait_until_the_fingers_are_ready(new):
    app = new(strong(limit=60))
    app.page.get_by_role("button", name="Heavy hangs").click()
    assert "Not yet" in app.text() and "You are at 85%" in app.text() and app.page.locator(".start").count() == 0, app.text()
    app = new(strong(bodyweight_kg=0))
    app.page.get_by_role("button", name="Heavy hangs").click()
    assert app.page.locator(".start").count() == 0
    app.page.get_by_label("Your weight").fill("70")
    app.page.keyboard.press("Enter")
    app.page.wait_for_selector(".start")


def deleting_tests_and_undo_move_the_max(new):
    app = new(strong(logs=[test_log(60, 75, max_before=70), test_log(3, 80, max_before=75)]))
    limit = lambda: app.saved()["grips"][0]["max_both_kg"]
    app.page.locator(".logs button").nth(1).click()  # the older one, which the max did not come from
    assert limit() == 80, limit()
    app.run(1)
    app.tap("Undo")
    assert limit() == 80 and len(app.saved()["logs"]) == 2, limit()
    for left in (75, 70):
        app.run(1)
        app.page.locator(".logs button").first.click()
        assert limit() == left, (left, limit())
    app.run(1)
    app.tap("Undo")
    assert limit() == 80 and [l["max_before"] for l in app.saved()["logs"]] == [70, 75], app.saved()["logs"]


def progress_shows_from_the_second_test(new):
    app = new(strong(logs=[test_log(60, 75)]))
    assert app.page.locator(".line").count() == 0 and "114% of your bodyweight" in app.text(), app.text()
    app = new(strong(logs=[test_log(60, 75), test_log(30, 70, 2, 2), test_log(20, 77.5), test_log(3, 80)]))
    assert app.page.locator(".line i").count() == 3 and "80 kg" in app.page.inner_text(".line + .ends"), app.text()
    assert "Max test: 77.5 kg, Half crimp, 20 mm" in app.text(), app.text()


def no_hangs_remember_their_weights(new):
    saved = data(equipment="Weights")
    saved["grips"][0]["weight_one_kg"] = 12.5
    app = new(saved)
    app.page.click(".start")
    app.run(130)
    entry = app.saved()["logs"][0]
    assert [(l["style"], l["kg"], l["holds"]) for l in entry["loads"]] == [("Half_Crimp", 12.5, 4), ("Full_Crimp", 0, 4)], entry
    app.page.click(".start")
    assert "Half crimp, 17 mm: 12.5 kg" in words(app), words(app)


TESTS = [t for t in list(globals().values()) if callable(t) and getattr(t, "__code__", None) and t.__code__.co_varnames[:1] == ("new",)]


class Files(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass


class Server(http.server.ThreadingHTTPServer):
    request_queue_size = 128  # the default of 5 refuses connections here

    def handle_error(self, request, client_address):
        pass  # a page that closed before its files arrived


def run_some(tests, url):
    failed = []
    with sync_playwright() as p:
        browser = p.chromium.launch(channel="msedge")
        for test in tests:
            apps = []

            def new(saved=None):
                apps.append(App(browser, url, saved))
                apps[-1].page.on("pageerror", lambda e: errors.append(str(e)))
                return apps[-1]

            errors = []
            try:
                test(new)
                assert not errors, errors
                print("ok   ", test.__name__, flush=True)
            except Exception:
                failed.append(test.__name__)
                print("FAIL ", test.__name__ + "\n" + traceback.format_exc(limit=-2), flush=True)
            for app in apps:
                app.context.close()
        browser.close()
    return failed


def main():
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")  # the Windows console may not be
    server = Server(("127.0.0.1", 0), functools.partial(Files, directory=str(DOCS)))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    url = f"http://localhost:{server.server_address[1]}/"
    workers = 4
    with concurrent.futures.ThreadPoolExecutor(workers) as pool:
        failed = sum(pool.map(lambda n: run_some(TESTS[n::workers], url), range(workers)), [])
    print(f"{len(TESTS) - len(failed)} of {len(TESTS)} passed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
