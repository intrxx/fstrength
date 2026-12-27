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
    app = new(data([log(1440 * n) for n in range(5, 0, -1)]))
    before = app.saved()["logs"]
    button = app.page.locator(".logs button").nth(1)
    button.scroll_into_view_if_needed()
    button.dblclick(no_wait_after=True)
    assert len(app.saved()["logs"]) == 4, len(app.saved()["logs"])
    app.run(1)
    app.page.locator(".logs button").first.click()
    assert len(app.saved()["logs"]) == 3 and "2 sessions deleted" in app.text()
    app.run(1)
    app.tap("Undo")
    assert app.saved()["logs"] == before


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
