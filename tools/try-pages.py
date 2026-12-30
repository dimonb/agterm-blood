#!/usr/bin/env python3
"""Tries the scripts of the pages for reviews and files in a headless WebKit, on macOS and Linux: make test-pages [CASES="name name"]

The page is the one that the app makes, and the app answers it: the test in src/page_try_tests.blood runs the real one without windows
and is at the other end of a socket. What the user does is real input of the browser. The web view of the app itself is not in this:
tools/try-calls.py starts that. Every wait has a limit, and a run in which a case or the app was left out fails.
"""
import contextlib
import json
import os
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import traceback

from playwright.sync_api import sync_playwright

TEST = "the pages of reviews and viewers in a web view"
SESSION = "a"
CASES = []
LIMIT = 120  # seconds for one case

# As native/pages.m has it: the look first, then the script, before the document's own text. `told` stands for the app. Playwright
# joins the scripts of a page, hence the last semicolon.
BEFORE = """(() => {
  const told = []
  Object.defineProperty(window, 'webkit', {value: {messageHandlers: {agterm: {postMessage: m => { told.push(JSON.stringify(m)); return Promise.resolve(true) }}}}})
  window.taken = () => told.splice(0)
  const look = document.createElement('style'); look.textContent = %s
  // There is no element yet, where a WKWebView has the first one.
  new MutationObserver((_, o) => { if (document.documentElement) { o.disconnect(); (document.head || document.documentElement).prepend(look) } }).observe(document, {childList: true})
})();"""


def case(work):
    CASES.append(work)
    return work


class App:
    """The app at the other end of the socket. It answers each line with one of its own."""

    def __init__(self, wire, home):
        self.wire, self.lines, self.home = wire, wire.makefile("rb"), home

    def ask(self, **what):
        self.wire.sendall(json.dumps(what).encode() + b"\n")
        line = self.lines.readline()
        assert line, f"the app ended at {what}"
        return json.loads(line)


class Page:
    """A page of the app in a tab. `late` holds back what the app answers."""

    def __init__(self, app, browser, name, text, cmd, args):
        self.app, self.said, self.waiting, self.held = app, [], [], False
        got = app.ask(file=name, text=text, cmd=json.dumps({"cmd": cmd, "target": SESSION, "args": args}))
        self.answer = json.loads(got["said"])
        assert self.answer["ok"] and len(got["pages"]) == 1, f"{cmd}: {got['said']}, {len(got['pages'])} pages"
        page = got["pages"][0]
        self.id = page["page"]
        assert page["script"] and page["html"], "the app made no page"
        self.tab = browser.new_page(viewport={"width": 824, "height": 600})
        self.tab.set_default_timeout(10_000)
        self.errors = []
        self.tab.on("pageerror", lambda e: self.errors.append(str(e)))
        self.tab.add_init_script(BEFORE % json.dumps(page["css"]))
        self.tab.add_init_script(page["script"])
        self.load = page["load"]
        self.tab.route("**/*", lambda route: route.fulfill(body=page["html"], content_type="text/html; charset=utf-8"))

    def start(self):
        self.tab.goto("http://page.test/")
        assert not self.errors, self.errors
        self.waiting += self.app.ask(event="loaded", of={"kind": "loaded", "page": self.id, "load": self.load})["sent"]
        self.settle()
        self.did()

    def settle(self):
        """Lets the app hear and answer until neither has more to say. The page tells of itself 80 ms after the last change."""
        quiet = 0
        while quiet < 2:
            told = [json.loads(m) for m in self.js("taken()")]
            for m in told:
                if "review" in m:
                    self.said.append(m["review"])
                self.waiting += self.app.ask(event="view", of={"kind": "view", "page": self.id, **m})["sent"]
            run = [] if self.held else self.waiting
            if run:
                self.waiting = []
            for call in run:
                if call["page"] == self.id:
                    self.tab.evaluate("async () => {" + call["script"] + "}")
            quiet = 0 if told or run else quiet + 1
            self.tab.wait_for_timeout(100)
        assert not self.errors, self.errors

    @contextlib.contextmanager
    def late(self):
        self.held = True
        yield
        self.held = False
        self.settle()

    def js(self, what):
        return self.tab.evaluate(what)

    def key(self, *keys):
        for k in keys:
            self.tab.keyboard.press(k)
            self.settle()

    def type(self, text):
        self.tab.keyboard.type(text)
        self.settle()

    def spot(self, at):
        """The middle of an element in view, without scrolling to it as Playwright would."""
        box = self.tab.locator(at).first.bounding_box()
        assert box, f"{at} is not drawn"
        x, y = box["x"] + min(box["width"] / 2, 60), box["y"] + min(box["height"] / 2, 20)
        assert 0 <= y < self.js("innerHeight"), f"{at} is out of view at {y}"
        return x, y

    def click(self, at):
        self.tab.mouse.click(*self.spot(at))
        self.settle()

    def point(self, at):
        x, y = self.spot(at)
        self.tab.mouse.move(x - 3, y)
        self.tab.mouse.move(x, y)
        self.settle()

    def did(self):
        """What the page told the app to do since the last time."""
        said, self.said = self.said, []
        return [m["do"] for m in said if m["do"] != "typed"]

    def text(self, at):
        return self.tab.locator(at).all_inner_texts()

    def editor(self):
        """The text of the open note, None without one, and whether it has the keyboard."""
        return self.js("(() => { const a = document.querySelector('.agv-editor textarea'); return a ? [a.value, a === document.activeElement] : null })()")

    def close(self):
        self.tab.close()


class Review(Page):
    def __init__(self, app, browser, text, name="/try.txt"):
        super().__init__(app, browser, name, text, "review.open", {"review": {"open": {"file": name}}})
        self.review = self.answer["result"]["id"]

    def ask(self, cmd, **more):
        got = self.app.ask(cmd=json.dumps({"cmd": cmd, "args": {"review": {"id": self.review, **more}}}))
        self.waiting += got["sent"]
        self.settle()
        answer = json.loads(got["said"])
        assert answer["ok"], f"{cmd}: {answer}"
        return answer["result"]

    def note(self, line, text):
        self.ask("review.note", anchor={"lines": {"first": line, "last": line}}, text=text)

    def notes(self):
        """What the app has, by the last line of each."""
        return {n["anchor"]["lines"]["last"]: n["text"] for n in self.ask("review.show")["review"]["draft"]["notes"]}

    def close(self):
        self.app.ask(cmd=json.dumps({"cmd": "review.cancel", "args": {"review": {"id": self.review}}}))
        super().close()


def same(what, got, want):
    assert got == want, f"{what}: {got!r}, not {want!r}"


class File(Page):
    """A page of a file. The app looks at the disk whether it is one, and reads it from its files in memory."""

    def __init__(self, app, browser, text, name):
        name = os.path.join(app.home, name)
        with open(name, "w") as f:
            f.write(text)
        super().__init__(app, browser, name, text, "session.overlay.open", {"textFile": name})

    def close(self):
        self.app.ask(cmd=json.dumps({"cmd": "session.overlay.close", "target": SESSION, "args": {}}))
        super().close()


def line(n):
    return f"pre.agv > i:nth-of-type({n})"


LINES = "".join(f"line {n}\n" for n in range(1, 201))
CURRENT = "[...document.querySelectorAll('.agv-cur')].map(e => e.matches('.agv-item') ? 'note ' + e.dataset.key : e.textContent)"


@case
def a_click_writes_a_note(open):
    p = open(LINES)
    p.click(line(3))
    same("the open note", p.editor(), ["", True])
    p.type("why?")
    p.key("Meta+Enter")
    same("what the page said", p.did(), ["write", "save"])
    same("the app's notes", p.notes(), {3: "why?"})
    same("the page's notes", (p.editor(), p.text(".agv-mine"), p.text(line(3) + " + .agv-item")), (None, ["why?"], ["why?"]))
    same("the marked lines", p.js("[...document.querySelectorAll('[data-noted]')].map(e => e.textContent)"), ["line 3"])
    # Escape brings back what the note was, and the button takes it away.
    p.click(".agv-item")
    p.type(" No.")
    same("the changed text", p.editor(), ["why? No.", True])
    p.key("Escape")
    same("after Escape", (p.editor(), p.notes()), (None, {3: "why?"}))
    p.click(".agv-item")
    p.click(".agv-bad")
    same("after Delete", (p.did(), p.notes(), p.text(".agv-item")), (["write", "undo", "write", "delete"], {}, []))


@case
def keys_step_and_end_it(open):
    p = open(LINES)
    # The first one only shows where the keys are.
    p.key("j", "j", "j", "k", "j")
    same("where the keys are", p.js(CURRENT), ["line 3"])
    p.key("a")
    p.type("x")
    p.key("Meta+Enter", "ArrowDown")
    same("the line after a note", p.js(CURRENT), ["line 4"])
    p.key("q")
    same("the question", (p.js("V.bar.classList.contains('agv-asks')"), p.text(".agv-asked")), (True, ["Press ⌘↵ again"]))
    p.key("j")
    same("another key takes it back", (p.js("V.bar.classList.contains('agv-asks')"), p.js(CURRENT)), (False, ["line 5"]))
    p.did()
    p.key("q", "q")
    same("what the page said", p.did(), ["submit", "submit"])
    answer = json.loads(p.app.ask(cmd=json.dumps({"cmd": "review.result", "args": {"review": {"id": p.review}}}))["said"])["result"]["review"]["answer"]
    same("the answer", (answer["outcome"], answer["notes"]), ("submitted", [{"lines": "3", "text": "x"}]))


@case
def a_pick_closes_the_open_note(open):
    p = open(LINES)
    p.note(2, "first")
    p.note(150, "far")
    p.click(".agv-item")
    p.type(" more")
    p.did()
    p.click("button[title^='Your notes']")
    same("the list", p.text(".agv-row"), ["2\nfirst", "150\nfar"])
    p.click(".agv-row:nth-child(2)")
    same("what the page said", p.did(), ["leave"])
    same("the open note", (p.editor(), p.notes()), (None, {2: "first more", 150: "far"}))
    same("where the keys are", p.js(CURRENT), ["line 150", "note 150"])
    p.spot(".agv-item.agv-cur")


@case
def a_refused_text_stays(open):
    p = open(LINES)
    p.note(2, "first")
    p.note(150, "far")
    p.click(".agv-item")
    # Over the 64 KB that a note may have, in few lines, so that the list button and the note both stay in view.
    p.tab.locator(".agv-editor textarea").evaluate("a => { a.setRangeText('é'.repeat(33000)); a.style.maxHeight = '80px' }")
    p.type("!")
    p.js("scrollTo(0, 7)")
    p.settle()
    p.did()
    p.click("button[title^='Your notes']")
    p.click(".agv-row:nth-child(2)")
    text, keys = p.editor()
    same("what the page said", p.did(), ["leave"])
    same("the open note", (len(text), keys), (33006, True))
    same("the view", p.js("scrollY"), 7)
    same("the app's notes", p.notes(), {2: "first", 150: "far"})
    assert p.js("!R.problem.hidden") and "64 KB" in p.text(".agv-problem")[0], p.text(".agv-problem")


@case
def a_late_answer(open):
    p = open(LINES)
    p.note(2, "first")
    p.note(150, "far")
    p.click(".agv-item")
    p.click("button[title^='Your notes']")
    with p.late():
        p.click(".agv-row:nth-child(2)")
        same("before the answer", (p.editor()[0], p.js("scrollY")), ("first", 0))
    same("after the answer", (p.editor(), p.js(CURRENT)), (None, ["line 150", "note 150"]))
    # What is typed until an answer to something else comes stays in the note, and so does the keyboard.
    p.key("a")
    with p.late():
        p.type("ab")
        p.note(3, "from a script")
        p.type("cd")
        p.key("ArrowLeft")
    same("the open note", p.editor(), ["farabcd", True])
    same("the cursor in it", p.js("document.activeElement.selectionStart"), 6)
    same("the page's notes", p.text(".agv-mine"), ["first", "from a script", ""])


@case
def the_line_under_the_mouse_is_marked(open):
    p = open(LINES)
    p.note(2, "first")
    p.point(line(6))
    same("without a note", p.js(CURRENT), ["line 6"])
    p.key("p")
    same("on a note", p.js(CURRENT), ["line 2", "note 2"])
    p.point(line(5))
    same("a note and the mouse", p.js(CURRENT), ["note 2", "line 5"])
    p.key("a")
    p.type("here")
    p.key("Meta+Enter")
    same("the app's notes", p.notes(), {2: "first", 5: "here"})


@case
def typing_leaves_the_view_alone(open):
    p = open(LINES)
    p.js("scrollTo(0, 300)")
    p.settle()
    p.click(line(41))  # near the bottom edge, so that the page scrolls to show the whole note
    was = p.js("scrollY")
    p.js("(() => { const real = scrollBy.bind(window); window.moved = []; window.scrollBy = (x, y) => { moved.push(y); real(x, y) } })()")
    seen = []
    for k in ["w", "h", "y", "Backspace", "x"]:
        p.key(k)
        seen.append(p.js("scrollY"))
    same("the view after each key", seen, [was] * len(seen))
    # #541: the page still asks for a part of a point at each key. It stays here, but the web view of macOS moves by a whole one.
    # With that repaired there is no call at all: same("the calls", p.js("moved"), []).
    assert all(abs(y) < 1 for y in p.js("moved")), p.js("moved")


def table(columns, rows):
    row = lambda cells: "|" + "|".join(cells) + "|\n"
    return row(columns) + row(["---"] * len(columns)) + "".join(row(r) for r in rows)


SENTENCE = "a cell with a sentence that goes on for quite a while"
WIDTHS = "[...document.querySelectorAll('table')].map(t => ({wide: t.classList.contains('agv-wide'), over: t.scrollWidth - t.clientWidth, most: Math.max(...[...t.rows[0].cells].map(e => e.getBoundingClientRect().width))}))"
FITS = "document.documentElement.scrollWidth <= innerWidth"


@case
def wide_tables_scroll_in_place(open):
    p = open("# T\n\n" + table([f"c{i}" for i in range(14)], [[SENTENCE] * 14] * 2) + "\n" + table(["one", "two"], [["a", "b"]]) + "\n" + table(["a", "b", "c"], [[SENTENCE * 2] * 3]), "/try.md")
    many, words, few = p.js(WIDTHS)
    # 320 points for the text of a column, its padding and its line.
    assert many["wide"] and many["over"] > 1000 and 150 < many["most"] <= 341, many
    assert not words["wide"] and words["over"] <= 0 and not few["wide"] and few["over"] <= 0, (words, few)
    assert p.js(FITS), "the page scrolls sideways"


@case
def a_table_with_an_open_note_follows_the_width(open):
    wide = table([f"c{i}" for i in range(14)], [[SENTENCE] * 14])
    p = open("# T\n\n" + table(["what", "why"], [["first", SENTENCE], ["second", SENTENCE]]) + "\n" + wide, "/try.md")
    p.click("table tr:nth-child(1) td")
    same("the open note", p.editor(), ["", True])
    p.js("document.querySelectorAll('table')[1].scrollLeft = 3500")
    for width in (600, 824, 749):  # the last is what a page zoomed to 110 % gets
        p.tab.set_viewport_size({"width": width, "height": 600})
        p.settle()
        same(f"the table at {width}", [t["wide"] for t in p.js(WIDTHS)], [False, True])
        # The note is a point wider than the table, by the table's outer line.
        assert p.js(WIDTHS)[0]["over"] <= 1 and p.js(FITS), p.js(WIDTHS)
        same(f"the keyboard and the other table at {width}", (p.editor(), p.js("document.querySelectorAll('table')[1].scrollLeft")), (["", True], 3500))


@case
def find_opens_a_section_and_scrolls_its_table(open):
    rows = [[SENTENCE] * 13 + ["needle"]]
    p = open("# T\n\nneedle\n\n<details><summary>more</summary>\n\n" + table([f"c{i}" for i in range(14)], rows) + "\n</details>\n\n## End\n", "/try.md")
    same("the section", p.js("document.querySelector('details').open"), False)
    p.key("/")
    p.type("needle")
    p.tab.wait_for_timeout(200)  # Find waits a moment for more letters
    p.settle()
    same("the first match", p.text(".agv-count"), ["1 of 2"])
    p.key("Enter")
    same("the second", (p.text(".agv-count"), p.js("document.querySelector('details').open")), (["2 of 2"], True))
    seen = p.js("(() => { const b = V.hit(1).getBoundingClientRect(), t = document.querySelector('table').getBoundingClientRect(); return b.width > 0 && b.left >= t.left && b.right <= t.right && b.top > 30 && b.bottom < innerHeight })()")
    assert seen, "the match in the last column is not in view"
    p.key("Escape", "f")
    same("the headings", p.text(".agv-row"), ["1\nT", "2\nEnd"])
    p.key("ArrowDown", "Enter")
    same("the heading in the bar", p.text(".agv-parts .agv-name"), ["End"])


@case
def a_file_without_a_review(open):
    p = open('name,why\nab,"x, y"\nabcdef,z\n', "try.csv", kind=File)
    same("the columns", p.text("pre.agv > i"), ["name    why", "ab      x, y", "abcdef  z"])
    same("the bar", p.text(".agv-bar button[aria-pressed=true]:not([hidden])"), ["Columns"])
    p.key("e", "w", "/")
    p.type("ab")
    p.tab.wait_for_timeout(200)
    p.settle()
    same("as it was written", (p.text("pre.agv > i")[1], p.text(".agv-count"), p.js("document.body.className")), ('ab,"x, y"', ["1 of 2"], "wrap"))


def run(cases, app, browser):
    ran = 0
    for work in cases:
        pages = []
        signal.alarm(LIMIT)

        def open(*args, kind=Review):
            pages.append(kind(app, browser, *args))
            pages[-1].start()
            return pages[-1]

        try:
            work(open)
            assert pages, "it opened no page"
            ran += 1
            print(f"ok: {work.__name__}", flush=True)
        except Exception as e:
            here = [f"  line {f.lineno}: {f.line}" for f in traceback.extract_tb(e.__traceback__) if f.filename == __file__]
            print(f"FAILED: {work.__name__}", *here[1:], f"{type(e).__name__}: {e}", sep="\n", file=sys.stderr, flush=True)
        finally:
            for p in pages:
                p.close()
            signal.alarm(0)
    return ran


def main():
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))  # ends what it started, as below
    names = sys.argv[1:]
    cases = [c for c in CASES if not names or c.__name__ in names]
    assert cases and len(cases) == (len(set(names)) or len(CASES)), f"no such case; there are {[c.__name__ for c in CASES]}"
    home = os.path.realpath(tempfile.mkdtemp(prefix="agp", dir="/tmp"))
    env = {k: v for k, v in os.environ.items() if not k.startswith("AGTERM_")}
    # A verdict that is kept would end the test before it begins.
    env.update(AGTERM_BLOOD_TRY_PAGES=home + "/s", BLOOD_NO_VERDICT_CACHE="1")
    ran, test = 0, None

    def stuck(*_):
        """A script that never ends holds Playwright, which has no limit for it. What this started ends when its pipes and socket do."""
        print(f"FAILED: a case took over {LIMIT} s, after those above", file=sys.stderr, flush=True)
        shutil.rmtree(home, ignore_errors=True)
        os._exit(1)

    signal.signal(signal.SIGALRM, stuck)
    with socket.socket(socket.AF_UNIX) as listener, open(home + "/log", "w+") as log:
        listener.bind(home + "/s")
        listener.listen(1)
        listener.settimeout(1)
        try:
            test = subprocess.Popen([os.environ.get("BLOOD") or "blood", "test", "-k", TEST], env=env, stdin=subprocess.DEVNULL, stdout=log, stderr=log)
            end, wire = time.monotonic() + 1500, None  # it is compiled first
            while not wire:
                assert test.poll() is None, "the app ended before it came"
                assert time.monotonic() < end, "the app did not come"
                with contextlib.suppress(TimeoutError):
                    wire = listener.accept()[0]
            wire.settimeout(60)
            with wire, sync_playwright() as play:
                browser = play.webkit.launch()
                try:
                    ran = run(cases, App(wire, home), browser)
                finally:
                    browser.close()
                wire.shutdown(socket.SHUT_RDWR)
            same("the end of the app", test.wait(60), 0)
            log.seek(0)
            assert "passed=1 failed=0 skipped=0" in log.read(), "the app's test did not run"
        except Exception:
            ran = 0
            log.seek(0)
            print(log.read()[-4000:], traceback.format_exc(), file=sys.stderr, flush=True)
        finally:
            if test and test.poll() is None:
                test.terminate()
                with contextlib.suppress(subprocess.TimeoutExpired):
                    test.wait(10)
                if test.poll() is None:
                    test.kill()
            shutil.rmtree(home, ignore_errors=True)
    print(f"{ran} of {len(cases)} cases passed")
    sys.exit(0 if ran == len(cases) else 1)


if __name__ == "__main__":
    main()
