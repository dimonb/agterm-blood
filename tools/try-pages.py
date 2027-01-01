#!/usr/bin/env python3
"""Tries the scripts of the pages for reviews and files in a headless WebKit, on macOS and Linux: make test-pages [CASES="name name"]

The page is the one that the app makes, and the app answers it: the test in src/page_try_tests.blood runs the real one without windows
and is at the other end of a socket. What the user does is real input of the browser. The web view of the app itself is not in this:
tools/try-calls.py starts that. Every case has a limit, and a run in which a case or the app was left out fails.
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
FAR_SESSION = "5e550000-0000-4000-8000-000000000001"
CASES = []
LIMIT = 120  # seconds for one case

# As native/pages.m has it: the look first, then the script, before the document's own text. `told` stands for the app. Playwright
# joins the scripts of a page, hence the last semicolon.
BEFORE = """(() => {
  const told = []
  Object.defineProperty(window, 'webkit', {value: {messageHandlers: {agterm: {postMessage: m => { told.push(JSON.stringify(m)); return Promise.resolve(true) }}}}})
  window.taken = () => told.splice(0)
  const look = window.agtermStyle = document.createElement('style'); look.textContent = %s
  // The app's scripts run in no frame of a page, and Playwright's in each.
  if (window !== window.top) return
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

    more = {}  # goes with every line to the app

    def __init__(self, app, browser, name, text, cmd, args, target=SESSION, **more):
        self.app, self.said, self.switched, self.waiting, self.held, self.anew, self.loads = app, [], 0, [], False, [], []
        got = app.ask(file=name, text=text, cmd=json.dumps({"cmd": cmd, "target": target, "args": args}), **more)
        self.answer = json.loads(got["said"])
        self.loads = got["loads"]
        assert self.answer["ok"] and len(got["pages"]) == 1, f"{cmd}: {got['said']}, {len(got['pages'])} pages"
        self.browser = browser
        self.show(got["pages"][0])

    def show(self, page):
        self.id = page["page"]
        assert page["script"] and page["html"], "the app made no page"
        self.tab = self.browser.new_page(viewport={"width": 824, "height": 600})
        self.tab.set_default_timeout(10_000)
        self.errors, self.asked = [], []
        self.tab.on("request", lambda r: self.asked.append(r.url))
        self.tab.on("pageerror", lambda e: self.errors.append(str(e)))
        self.tab.add_init_script(BEFORE % json.dumps(page["css"]))
        self.tab.add_init_script(page["script"])
        self.load, self.html = page["load"], page["html"]
        self.tab.route("**/*", lambda route: route.abort())  # a link in the page leads nowhere
        self.tab.route("http://page.test/", lambda route: route.fulfill(body=self.html, content_type="text/html; charset=utf-8"))

    def start(self):
        self.newest()
        self.tab.goto("http://page.test/")
        assert not self.errors, self.errors
        self.waiting += self.app.ask(event="loaded", of={"kind": "loaded", "page": self.id, "load": self.load})["sent"]
        self.settle()
        self.first = list(self.said)
        self.did()

    def settle(self):
        """Lets the app hear and answer until neither has more to say. The page tells of itself 80 ms after the last change."""
        quiet = 0
        while quiet < 2:
            told = [json.loads(m) for m in self.js("taken()")]
            for m in told:
                if "review" in m:
                    self.said.append(m["review"])
                self.switched += "diff" in m
                got = self.app.ask(event="view", of={"kind": "view", "page": self.id, **m}, **self.more)
                self.waiting += got["sent"]
                self.anew += got["pages"]
                self.loads += got["loads"]
            if not self.held and self.loads:
                self.reload()
                quiet = 0
                continue
            run = [] if self.held else self.waiting
            if run:
                self.waiting = []
            for call in run:
                if call["page"] == self.id:
                    self.tab.evaluate("async () => {" + call["script"] + "}")
            quiet = 0 if told or run else quiet + 1
            self.tab.wait_for_timeout(100)
        assert not self.errors, self.errors

    def newest(self):
        """Of the documents that the app gave the page only the last one counts."""
        for load in self.loads:
            assert load["page"] == self.id, load["page"]
            self.load, self.html = load["load"], load["html"]
        self.loads = []

    def reload(self):
        self.newest()
        self.tab.goto("http://page.test/")
        got = self.app.ask(event="loaded", of={"kind": "loaded", "page": self.id, "load": self.load}, **self.more)
        self.waiting, self.loads = got["sent"], got["loads"]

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
    def __init__(self, app, browser, text, name="/try.txt", cards=None, target=SESSION, **more):
        if cards:
            more["cards"] = "/cards.json"
            app.ask(file="/cards.json", text=json.dumps(cards))
        super().__init__(app, browser, name, text, "review.open", {"review": {"open": {"file": name, **more}}}, target=target)
        self.review = self.answer["result"]["id"]

    def ask(self, cmd, **more):
        got = self.app.ask(cmd=json.dumps({"cmd": cmd, "args": {"review": {"id": self.review, **more}}}))
        self.waiting += got["sent"]
        self.settle()
        answer = json.loads(got["said"])
        assert answer["ok"], f"{cmd}: {answer}"
        return answer["result"]

    def tint(self, tint):
        self.waiting += self.app.ask(tint=tint)["sent"]
        self.settle()

    def size(self, size):
        self.waiting += self.app.ask(size=size)["sent"]
        self.settle()

    def move(self, to):
        """Shows the review over the session `to`, where it gets a page of its own."""
        got = self.app.ask(cmd=json.dumps({"cmd": "review.move", "target": to, "args": {"review": {"id": self.review}}}))
        assert json.loads(got["said"])["ok"], got
        self.anew = got["pages"]
        self.goes()

    def goes(self):
        """The review went to another session, and the user goes on in its page there."""
        assert len(self.anew) == 1, "the review has no new page"
        self.tab.close()
        self.show(self.anew.pop())
        self.waiting = []
        self.start()

    def note(self, line, text):
        self.ask("review.note", anchor={"lines": {"first": line, "last": line}}, text=text)

    def notes(self):
        """What the app has, by the last line of each."""
        return {n["anchor"]["lines"]["last"]: n["text"] for n in self.ask("review.show")["review"]["draft"]["notes"]}

    def replies(self):
        """What the app has of the cards: the picks, or None for none of them, and the text."""
        return {k: (None if r["none"] else r["picks"], r["text"]) for k, r in self.ask("review.show")["review"]["draft"]["replies"].items()}

    def close(self):
        self.app.ask(cmd=json.dumps({"cmd": "review.cancel", "args": {"review": {"id": self.review}}}))
        super().close()


class Folder(Page):
    """A review of a folder of real files: {path: text}. The tree of the page is not in this, so `goes_to` does what a click there does."""

    more = {"reads": True}

    def __init__(self, app, browser, files, cards=None, git=False):
        self.folder = tempfile.mkdtemp(prefix="f", dir=app.home)
        for path, text in files.items():
            self.write(path, text)
        if git:
            for args in (("init", "-q"), ("add", "."), ("-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "x")):
                subprocess.run(["git", "-C", self.folder, *args], check=True)
        more = {}
        if cards:
            more["cards"] = "/cards.json"
            app.ask(file="/cards.json", text=json.dumps(cards))
        super().__init__(app, browser, "/none", "", "review.open", {"review": {"open": {"kind": "folder", "file": self.folder, **more}}}, reads=True)
        self.review = self.answer["result"]["id"]

    def write(self, path, text):
        path = os.path.join(self.folder, path)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as f:
            f.write(text if isinstance(text, bytes) else text.encode())

    def ask(self, cmd, args, later=0):
        got = self.app.ask(cmd=json.dumps({"cmd": cmd, "target": SESSION, "args": args}), later=later, reads=True)
        self.waiting += got["sent"]
        self.loads += got["loads"]
        self.settle()
        return json.loads(got["said"])

    def goes_to(self, path):
        return self.ask("session.overlay.open.file", {"path": path})

    def later(self, ms):
        """The clock goes on, so the app looks at the folder again."""
        self.ask("tree", {}, later=ms)

    def notes(self):
        got = self.ask("review.show", {"review": {"id": self.review}})["result"]["review"]["draft"]["notes"]
        return [(n["anchor"]["path"], n["anchor"].get("lines", {}).get("first", 0), n["text"]) for n in got]

    def file(self):
        """The first line of the file on show."""
        return self.js("document.querySelector('pre.agv > i, .agv-lone, h1')?.textContent")

    def close(self):
        self.app.ask(cmd=json.dumps({"cmd": "review.cancel", "args": {"review": {"id": self.review}}}))
        super().close()


class FarReview(Review):
    """A review that one Mac keeps and another shows. The page is on the other one, until `lead` takes it home."""

    def __init__(self, app, browser, text, **more):
        app.ask(far=True, lead="here")
        super().__init__(Far(app), browser, text, target=FAR_SESSION, **more)

    def last(self):
        return self.js("R.last().text")

    def lead(self, who):
        """The user goes on at the other Mac."""
        self.anew = self.app.ask(lead=who, last=self.last())["pages"]
        self.goes()


class Far:
    """The two apps, as one that is asked."""

    def __init__(self, app):
        self.app, self.home = app, app.home

    def ask(self, **what):
        return self.app.ask(far=True, **what)


def same(what, got, want):
    assert got == want, f"{what}: {got!r}, not {want!r}"


class File(Page):
    """A page of a file. The app looks at the disk whether it is one, and reads it from its files in memory."""

    def __init__(self, app, browser, text, name, follow=False, **more):
        name = os.path.join(app.home, name)
        with open(name, "w") as f:
            f.write(text)
        super().__init__(app, browser, name, text, "session.overlay.open", {"textFile": name, **({"followFile": True} if follow else {})}, **more)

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
def the_buttons_in_place_of_a_review_are_heard(open):
    p = open(LINES)
    p.did()
    # As src/review_held.blood has them. The app does nothing with their words while the review shows.
    p.html = "<button data-held=reopen>Open Again</button><button data-held=cancel>Cancel</button>"
    p.tab.goto("http://page.test/")
    p.js("document.querySelector('button').click()")
    p.settle()
    same("a click by a script", p.did(), [])
    p.click("button[data-held=reopen]")
    same("a click of the user", p.did(), ["reopen"])


@case
def control_return_does_what_command_return_does(open):
    p, notes = open(LINES), {}
    for held, n in (("Control", 3), ("Meta", 5)):
        p.click(line(n))
        p.type("why?")
        p.key(held + "+Enter")
        notes[n] = "why?"
        same("a note", (p.did(), p.notes(), p.editor()), (["write", "save"], notes, None))
        # With the keyboard outside of the open note the key saves that one too, and the review stays.
        p.click(f'{line(n)} + .agv-item')
        p.type(" No.")
        p.js("document.activeElement.blur()")
        p.key(held + "+Enter")
        notes[n] = "why? No."
        same("from outside", (p.did(), p.notes(), p.editor()), (["write", "save"], notes, None))
        # In the filter of a list it is Return.
        p.key("m")
        p.key(held + "+Enter")
        same("in the filter of the list", (p.did(), p.js("V.menu.hidden"), p.editor()), ([], True, None))
        p.key(held + "+Enter")
        same("outside of a note", (p.did(), p.js("V.bar.classList.contains('agv-asks')")), (["submit"], True))
        # Another key takes the question back.
        p.key("j")
        p.did()
    same("what the tips name", p.js("document.body.innerHTML.includes('\u2303')"), False)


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
def a_note_being_typed_moves_with_its_review(open):
    p = open(LINES)
    later = "button[title^='Answer later']"
    p.click(line(3))
    p.type("half")
    same("Later at home", p.js(f"document.querySelector({json.dumps(later)}).hidden"), True)
    p.move("b")
    same("the note over the other session", p.editor(), ["half", True])
    p.type(" and more")
    p.move("a")
    same("the note back home", p.editor(), ["half and more", True])
    p.type("!")
    p.move("b")
    # The key is text while a note is open, and the button takes the review home with that.
    p.type("L")
    p.click(later)
    p.goes()
    same("the note after Later", (p.editor(), p.notes()), (["half and more!L", True], {3: "half and more!L"}))
    same("Later at home", p.js(f"document.querySelector({json.dumps(later)}).hidden"), True)
    assert "later" in p.ask("review.show")["review"]
    p.key("Meta+Enter")
    p.move("b")
    p.key("L")
    p.goes()
    same("the notes", (p.editor(), p.notes()), (None, {3: "half and more!L"}))


@case
def a_review_that_another_mac_shows(open):
    p = open(LINES, page=FarReview, cards=[{"kind": "question", "lines": "7", "text": "Why?"}])
    p.click(line(3))
    same("the new note", p.editor(), ["", True])
    p.type("half")
    p.type(" and more")
    same("the note while it is typed", p.editor(), ["half and more", True])
    p.key("Meta+Enter")
    same("the saved note", (p.editor(), p.notes()), (None, {3: "half and more"}))
    # A pick from the list closes the open note first, and the reply that opens can be typed in.
    p.click(line(5))
    p.type("five")
    p.click("button[title^='Questions']")
    p.key("Enter")
    same("the reply", p.editor(), ["", True])
    p.type("in words")
    p.key("Meta+Enter")
    same("both", (p.notes(), p.replies()["A1"]), ({3: "half and more", 5: "five"}, ([], "in words")))
    p.click(line(3))
    p.key("Escape")
    same("no note open", p.editor(), None)


@case
def a_note_being_typed_goes_with_the_lead(open):
    p = open(LINES, page=FarReview)
    p.click(line(3))
    p.type("half")
    # Typed in the moment that the lead moves: no app has heard of it.
    p.tab.keyboard.type(" and more")
    p.lead("host")
    same("the note on the review's own Mac", p.editor(), ["half and more", True])
    p.type("!")
    p.lead("here")
    same("the note on the other Mac again", p.editor(), ["half and more!", True])
    p.key("Meta+Enter")
    same("the notes", (p.editor(), p.notes()), (None, {3: "half and more!"}))


@case
def a_review_without_a_connection_takes_nothing(open):
    p = open(LINES, page=FarReview)
    p.click(line(3))
    p.type("half")
    p.waiting += p.app.ask(link="down")["sent"]
    p.settle()
    assert "No connection to studio" in p.text(".agv-problem")[0], p.text(".agv-problem")
    p.type(" lost")
    same("the note without a connection", p.editor(), ["half", True])
    p.waiting += p.app.ask(link="up")["sent"]
    p.settle()
    p.type(" kept")
    p.key("Meta+Enter")
    same("the notes", (p.editor(), p.notes()), (None, {3: "half kept"}))
    same("the word on the connection", p.js("document.querySelector('.agv-problem').hidden"), True)


@case
def a_note_on_an_element_moves_with_its_review(open):
    p = drawn(open, "<p id=one>one</p>\n<p id=two>two</p>")
    press(p, "#two")
    p.type("half")
    p.move("b")
    p.settle()
    same("the note over the other session", (p.editor(), p.notes()), (["half", True], {3: "half"}))
    p.type("!")
    p.click("button[title^='Answer later']")
    p.goes()
    p.settle()
    same("the note after Later", p.editor(), ["half!", True])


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
    p.js("(() => { const real = scrollBy.bind(window); window.moved = []; window.scrollBy = (x, y) => { moved.push(y); real(x, y) }; const to = scrollTo.bind(window); window.scrollTo = (x, y) => { moved.push(y - scrollY); to(x, y) } })()")
    seen = []
    for k in ["w", "h", "y", "Backspace", "x"]:
        p.key(k)
        seen.append(p.js("scrollY"))
    same("the view after each key", seen, [was] * len(seen))
    # #541: a part of a point leaves the page where it is here, but moves it by a whole one in the web view of macOS.
    same("the calls", p.js("moved"), [])
    p.key(*["Enter"] * 6)
    assert p.js("moved.length") and p.js("scrollY") > was, "a longer note stays in view"


PLAN = "# Plan\n\nfirst\n\nsecond\n\n" + "".join(f"paragraph {n}\n\n" for n in range(60))
CARDS = [
    {"kind": "question", "text": "Which **one**?", "lines": "3", "options": [{"label": "One", "recommended": True}, {"label": "Two"}]},
    {"kind": "question", "text": "What else?", "lines": "3-5", "multi": True, "options": [{"label": "a"}, {"label": "b"}]},
    {"kind": "question", "text": "Who?", "lines": "65"},
    {"kind": "remark", "text": "<img src=x onerror=alert(1)> [web](https://a.b/)\n\n## Head\n\n|a|b|\n|-|-|\n|" + "word " * 40 + "|b|", "lines": "5"},
    {"kind": "change", "text": "all of it", "lines": None},
]
CARD = "document.querySelector('.agv-card.agv-cur')?.dataset.key ?? null"
AT = "document.querySelector('.agv-at')?.innerText ?? null"
ASKED = "document.querySelector('.agv-bar .agv-main').textContent"


def card(key, n=None):
    return f".agv-card[data-key={key}]" + (f" >> .agv-choice >> nth={n}" if n is not None else "")


@case
def cards_stand_at_their_lines(open):
    p = open(PLAN, "/plan.md", cards=CARDS)
    same("the order", p.js("[...document.querySelectorAll('.agv-card')].map(e => [e.dataset.key, e.previousElementSibling?.textContent.slice(0, 5) ?? ''])")[1:3], [["A1", "first"], ["A2", "secon"]])
    same("on top", p.js("document.querySelector('.agv-card').dataset.key"), "A5")
    same("elements a card made", p.js("document.querySelectorAll('.agv-card img, .agv-card script').length"), 0)
    assert "<img src=x onerror=alert(1)>" in p.text(card("A4"))[0]
    same("the parts of the page", p.js("V.parts().length"), 1)
    same("the table of a card", p.js("[...document.querySelectorAll('.agv-card table')].map(t => t.className)"), [""])
    same("the counts", (p.js(ASKED), p.text("button[title^='Questions']")), ("Submit3", ["Inbox\n3"]))


@case
def picks_by_mouse(open):
    p = open(PLAN, "/plan.md", cards=CARDS)
    p.click(card("A1", 1))
    p.click(card("A1", 0))
    p.click(card("A2", 0))
    p.click(card("A2", 1))
    same("the picks", p.replies(), {"A1": (["One"], ""), "A2": (["a", "b"], "")})
    p.click(card("A2", 3))  # unselect all
    p.click(card("A2", 2))
    p.click(card("A1", 0))  # taken back
    same("none of several", p.replies(), {"A2": (None, "")})
    same("what is marked", p.js("[...document.querySelectorAll('.agv-choice[aria-checked=true]')].map(e => e.innerText)"), ["none of these"])
    same("the marked lines", p.js("[...document.querySelectorAll('[data-noted]')].map(e => [e.textContent, e.dataset.noted])"), [["second", "question"]])
    # Text takes the place of the pick where only one is asked for, and Escape brings that back.
    p.click(card("A1", 1))
    p.click(card("A1") + " .agv-text")
    p.type("mine")
    same("while it is typed", p.js("document.querySelectorAll('[data-key=A1] [aria-checked=true]').length"), 0)
    p.key("Escape")
    same("after Escape", (p.editor(), p.replies()["A1"]), (None, (["Two"], "")))
    p.did()
    p.js("document.addEventListener('click', e => { window.hit = [e.target.outerHTML, e.defaultPrevented] })")
    p.click(card("A4") + " a")
    same("a link opens no reply", (p.js("window.hit"), p.did(), p.editor()), (['<a href="https://a.b/">web</a>', False], [], None))


@case
def keys_go_through_the_cards(open):
    p = open(PLAN, "/plan.md", cards=CARDS)
    p.key("j", "j")
    same("the first line with a card", (p.js(CURRENT), p.js(AT)), (["first"], None))
    seen = []
    for k in "jjjjjjjk":
        p.key(k)
        seen.append((p.js(CARD), p.js(AT)))
    same("card by card and choice by choice", seen, [("A1", "One recommended"), ("A1", "Two"), (None, None), ("A2", "a"), ("A2", "b"), ("A2", "none of these"), ("A2", "select all"), ("A2", "none of these")])
    p.key("Space", "Shift+Tab", "Space", "Tab", "Tab")
    same("the picks", (p.replies(), p.js(CARD)), ({"A1": (["One"], ""), "A2": (None, "")}, "A4"))
    p.key("u")
    same("the next open question", (p.js(CARD), p.editor()), ("A3", None))
    p.spot(card("A3"))
    p.key("Enter")
    p.type("me")
    p.key("Meta+Enter")
    same("a reply in words", (p.replies()["A3"], p.editor(), p.js(ASKED)), (([], "me"), None, "Submit"))
    p.key("i")
    same("the list", p.text(".agv-row"), ["3\n✓ Which one?", "3-5\n✓ What else?", "65\n✓ Who?", "5\n<img src=x onerror=alert(1)> web Head a b " + "word " * 40 + "b", "file\nall of it"])
    same("its one current row", p.js("[...document.querySelectorAll('.agv-row[aria-selected]')].map(e => e.innerText)"), ["65\n✓ Who?"])
    p.key("Escape", "s")
    same("hidden", p.js("[...document.querySelectorAll('.agv-item')].filter(e => e.offsetHeight).length"), 0)
    p.key("i", "ArrowDown", "Enter")
    same("shown again by a pick, with its reply open", (p.js(CARD), p.js("document.body.classList.contains('agv-off')"), p.editor()), ("A2", False, ["", True]))
    p.key("Escape")
    p.did()
    p.key("Escape")
    same("Escape leaves the card", (p.js(CARD), p.js(CURRENT), p.did()), (None, ["second"], []))


@case
def a_submit_goes_to_an_open_question(open):
    p = open(PLAN, "/plan.md", cards=CARDS)
    p.js("scrollTo(0, 900)")
    p.settle()
    p.key("q")
    same("all are left", (p.js(ASKED), p.js(CARD), p.editor(), p.js("document.querySelectorAll('.agv-missing').length")), ("3 unanswered", "A1", None, 3))
    p.spot(card("A1"))
    p.click(card("A1", 0))
    p.click(card("A2", 0))
    p.click(".agv-bar .agv-main")
    same("one is left", (p.js(ASKED), p.editor(), p.js("[...document.querySelectorAll('.agv-missing')].map(e => e.dataset.key)")), ("1 unanswered", ["", True], ["A3"]))
    p.spot(card("A3"))
    p.type("me")
    p.key("Meta+Enter")
    same("answered", (p.js("document.querySelectorAll('.agv-missing').length"), p.replies()["A3"]), (0, ([], "me")))
    # A note on the whole file lets it through too.
    p.ask("review.answer", answers={"cards": {"A3": {}}})
    same("open again", p.js(ASKED), "Submit1")
    p.ask("review.note", anchor={}, text="later")
    same("with a note", p.js(ASKED), "Submit")
    p.did()
    p.click(".agv-bar .agv-main")
    answer = json.loads(p.app.ask(cmd=json.dumps({"cmd": "review.result", "args": {"review": {"id": p.review}}}))["said"])["result"]["review"]["answer"]
    same("the answer", [(r["id"], r["picks"], r.get("deferred", False)) for r in answer["replies"]], [("A1", ["One"], False), ("A2", ["a"], False), ("A3", [], True)])


@case
def keys_get_past_cards_that_fill_the_view(open):
    tall = {"kind": "remark", "text": "x\n" * 60}
    for text, name, lines, first, last in ((LINES, "/try.txt", "200", "line 1", "line 200"), (PLAN, "/plan.md", "125", "Plan", "paragraph 59")):
        p = open(text, name, cards=[{**tall, "lines": None}, {**tall, "lines": lines}])
        same("nothing is current", p.js(CURRENT), [])
        p.key("j")
        same("the first line", p.js(CURRENT), [first])
        p.spot(".agv-cur")
        p.key("k")
        same("the card above it", p.js(CARD), "A1")
        p.key("End")
        p.key("ArrowDown")
        same("the last line", p.js(CURRENT), [last])
        p.spot(".agv-cur")
        p.key("j")
        same("the card under it", p.js(CARD), "A2")
        # Hidden, they leave the line of the one the keys were on in view.
        p.key("s")
        same("its line", p.js(CURRENT), [last])
        p.spot(".agv-cur")
        p.close()


@case
def hiding_a_card_that_fills_the_view_shows_its_line(open):
    for text, name, at in ((LINES, "/try.txt", "line 65"), (PLAN, "/plan.md", "paragraph 29")):
        p = open(text, name, cards=[{"kind": "remark", "text": "x\n" * 60, "lines": "65"}])
        p.key("Tab")
        p.js("scrollBy(0, 100)")
        p.settle()
        same("only the card is in view", (p.js(CARD), p.js("[...document.querySelectorAll('pre.agv>i,[data-ls]')].some(e => { const b = e.getBoundingClientRect(); return b.bottom > V.H && b.top < innerHeight })")), ("A1", False))
        p.key("s")
        same("its line", p.js(CURRENT), [at])
        p.spot(".agv-cur")
        # But not when the user has gone elsewhere.
        p.key("s", "Tab")
        p.js("scrollTo(0, 0)")
        p.settle()
        p.key("s")
        same("the view", p.js("scrollY"), 0)
        p.close()


@case
def cards_of_a_text_file_and_of_an_empty_one(open):
    p = open(LINES, cards=[{"kind": "question", "text": "Sure?", "lines": "2-3", "options": [{"label": "Yes"}]}])
    same("under its last line", p.text(line(3) + " + .agv-card .agv-text"), ["Sure?"])
    p.click(card("A1", 0))
    same("the pick", p.replies(), {"A1": (["Yes"], "")})
    p.close()
    p = open("", "/empty.txt", cards=[{"kind": "question", "text": "Sure?", "lines": None, "options": [{"label": "Yes"}]}], fit=True)
    assert any(m["do"] == "fit" and m["wide"] > 300 and 100 < m["tall"] < 400 for m in p.first), p.first
    p.key("j", "Space")
    same("the pick", p.replies(), {"A1": (["Yes"], "")})


@case
def a_pick_closes_the_reply_of_another_card(open):
    p = open(PLAN, "/plan.md", cards=CARDS)
    p.click(card("A2") + " .agv-text")
    p.type("both")
    p.did()
    p.click(card("A1", 0))
    same("both are there", (p.did(), p.editor(), p.replies()), (["pick"], None, {"A1": (["One"], ""), "A2": ([], "both")}))
    # A pick from the list closes it too, and opens the reply of the card that was picked.
    p.click(card("A2") + " .agv-text")
    p.type("!")
    p.click("button[title^='Questions']")
    p.click(".agv-row:nth-child(2)")
    same("the list has the answered ones last", p.text(".agv-card.agv-writing .agv-text"), ["Which one?"])
    same("the reply that opened", (p.editor(), p.replies()["A2"]), (["", True], ([], "both!")))
    p.key("Escape")
    # Of several, a pick leaves the field open and the keyboard in it.
    p.click(card("A2") + " .agv-text")
    p.type("!")
    p.click(card("A2", 1))
    same("the open field", (p.editor(), p.replies()["A2"][0]), (["both!!", True], ["b"]))


@case
def a_click_in_a_list_picks_the_row_under_the_mouse(open):
    p = open(LINES)
    for n, text in ((1, "alpha"), (5, "beta"), (9, "gamma")):
        p.ask("review.note", anchor={"lines": {"first": n, "last": n}}, text=text)
    typed = "text => { V.filter.value = text; V.filter.dispatchEvent(new InputEvent('input')) }"
    rows = lambda: p.text(".agv-row .agv-name")
    # An input method may end its text while the button is down, and first take back what is unfinished.
    for how in ("picks", "beside", "elsewhere"):
        p.key("m")
        same("the rows", rows(), ["alpha", "beta", "gamma"])
        box = p.tab.locator(".agv-row").nth(1).bounding_box()
        p.tab.mouse.move(box["x"] + 60, box["y"] + box["height"] / 2)
        p.tab.mouse.down()
        for text in ("", "gam"):
            p.tab.evaluate(typed, text)
        same("the rows while the button is down", rows(), ["alpha", "beta", "gamma"])
        if how == "beside":
            p.tab.mouse.move(box["x"] + 60, box["y"] + 400)
        if how == "elsewhere":
            # The page never hears that the button is up, only that it is not down any more.
            p.tab.evaluate("dispatchEvent(new MouseEvent('mousemove', {buttons: 0}))")
        else:
            p.tab.mouse.up()
        if how == "picks":
            p.settle()
            same("the picked note", (p.js("V.menu.hidden"), ["beta" in t for t in p.text(".agv-item.agv-cur")]), (True, [True]))
        else:
            p.tab.wait_for_function("document.querySelectorAll('.agv-row').length === 1")
            same("filtered after it", (rows(), p.js("V.menu.hidden")), (["gamma"], False))
            p.tab.mouse.up()
            p.key("Escape")


def patch(*files):
    """A patch of `files`: each its path, the number of its lines, and those that changed."""
    text = ""
    for path, count, changed in files:
        text += f"diff --git a/{path} b/{path}\nindex 1..2 100644\n--- a/{path}\n+++ b/{path}\n@@ -1,{count} +1,{count} @@\n"
        for n in range(1, count + 1):
            if n not in changed:
                text += f" {path} {n}\n"
            elif n - 1 not in changed:  # git has all old lines of a change before the new ones
                run = [m for m in range(n, count + 1) if set(range(n, m + 1)) <= set(changed)]
                text += "".join(f"-{path} {m} old\n" for m in run) + "".join(f"+{path} {m} new\n" for m in run)
    return text


def diff(open, *files, cards=None, **more):
    return open(patch(*files), "/p.diff", cards=cards, kind="diff", path="git diff", **more)


FILE = "[...document.querySelectorAll('section.agv-file')].filter(e => !e.hidden).map(e => e.dataset.p).join()"
SHOWN = "[...document.querySelectorAll('section.agv-file:not([hidden]) i:not(.agv-cut)')].map(e => e.textContent)"
STRIPS = "[...document.querySelectorAll('section.agv-file:not([hidden]) s[data-own]')].map(e => +e.dataset.c)"


def at_row(text):
    """The line with this text, which can be in pieces of several colors."""
    return f"xpath=//section[not(@hidden)]//i[.='{text}']"


def places(p):
    return [(n["anchor"]["path"], n["anchor"].get("side"), n["anchor"].get("lines", {}).get("first"), n["anchor"].get("lines", {}).get("last"), n["text"]) for n in p.ask("review.show")["review"]["draft"]["notes"]]


@case
def a_diff_shows_one_file_at_a_time(open):
    p = diff(open, ("a.c", 120, [60, 90]), ("b.c", 9, []), ("c.c", 80, [40]))
    same("it opens at the first change", (p.js(FILE), p.js(CURRENT)), ("a.c", ["a.c 60 old"]))
    p.spot(at_row("a.c 60 old"))
    p.key("]")
    same("the next change", p.js(CURRENT), ["a.c 90 old"])
    p.key("]")
    same("on into another file", (p.js(FILE), p.js(CURRENT)), ("c.c", ["c.c 40 old"]))
    p.key("]")
    same("around to the first", (p.js(FILE), p.js(CURRENT)), ("a.c", ["a.c 60 old"]))
    p.key("[")
    same("and back", p.js(FILE), "c.c")
    p.key("K")
    same("the file before", (p.js(FILE), p.js("scrollY")), ("b.c", 0))
    p.key("K")
    same("the first file", p.js(FILE), "a.c")
    p.key("K")
    same("there is none before it", p.js(FILE), "a.c")
    p.key("J", "J", "J")
    same("the last", p.js(FILE), "c.c")
    same("marked words", p.js("[...document.querySelectorAll('section:not([hidden]) u')].map(e => e.textContent)"), ["old", "new"])


@case
def a_name_that_turns_text_around_is_spelled_out(open):
    p = diff(open, ("a.c", 9, [5]), ("x\u202ey.c", 9, [4]))
    p.key("Tab")
    same("the list", [t.split()[1] for t in p.text(".agv-row")], ["a.c", "x\\u{202e}y.c"])
    p.key("Escape")
    same("opened as it is shown", p.js("V.go('x\\\\u{202e}y.c')")["text"], "2 of 2: x\u202ey.c")


TURNS = [0x61C, 0x200E, 0x200F, *range(0x202A, 0x202F), *range(0x2066, 0x206A)]
ORDER = """text => { const e = [...document.querySelectorAll('pre.agv i, p')].find(e => e.offsetHeight && e.textContent === text), w = document.createTreeWalker(e, 4), at = []
  while (w.nextNode()) for (let k = 0; k < w.currentNode.length; k++) { const r = new Range(); r.setStart(w.currentNode, k); r.setEnd(w.currentNode, k + 1); if (r.getBoundingClientRect().width) at.push([r.getBoundingClientRect().left, w.currentNode.data[k]]) }
  return at.sort((a, b) => a[0] - b[0]).map(x => x[1]).join('') }"""
MARKS = "[...document.querySelectorAll('bdi[data-u]')].map(e => e.dataset.u)"


def reads(p, text):
    """The line in the order in which it is seen, without the marks."""
    return p.tab.evaluate(ORDER, text)


def copied(p, at):
    return p.js(f"(() => {{ const s = getSelection(); s.selectAllChildren({at}); const t = s.toString(); s.removeAllRanges(); return t }})()")


@case
def a_character_that_turns_text_around_has_a_mark(open):
    lines = [f"if (a {chr(c)}> b) return{chr(c)}; 12" for c in TURNS]
    p = open("\n".join(lines) + "\nplain\n", "a.c", page=File)
    same("the marks", p.js(MARKS), [f"{c:x}" for c in TURNS for _ in "12"])
    for text in lines:
        same(f"the order of {text!a}", reads(p, text), "if (a > b) return; 12")
    same("what is copied", copied(p, "document.querySelector('pre.agv i')"), lines[0])
    p.key("/")
    p.type("return\u202e;")
    p.tab.wait_for_timeout(200)
    p.settle()
    same("what is found", p.text(".agv-count"), ["1 of 1"])
    # The script has the same ones, and no others.
    same("those of the script", p.js("(() => { const all = []; for (let c = 0; c < 0x110000; c++) if (/\\p{Bidi_Control}/u.test(String.fromCodePoint(c))) all.push(c); return all })()"), TURNS)


@case
def marks_have_their_place_in_a_long_line(open):
    text = "x" * 20 + "\u202e" * 3 + "y" * 5000 + "needle"
    p = open(text + "\n", "a.txt", page=File)
    cell, left, wide = p.js("(() => { const { cell, left, walk } = V.lines(), t = V.read().all; return [cell, left, walk(t, 1, t.indexOf('needle'), () => false)] })()")
    # Each mark is as wide as the eight letters it shows.
    seen = p.js("(() => { const r = new Range(); r.setStart(document.querySelector('pre.agv i').lastChild, 0); r.setEnd(r.startContainer, 1); return r.getBoundingClientRect() })()")
    assert seen["width"] and abs(seen["left"] - left - (20 + 24) * cell) < 1 and abs(wide - (5000 + 20 + 24) * cell) < 2, (cell, left, wide, seen)


@case
def a_mark_at_the_start_of_the_page(open):
    p = open("\u202eabc\n", "a.txt", page=File)
    same("where the lines start", p.js("Math.round(V.lines().left - V.rect(document.querySelector('pre.agv i')).left)"), 64)


@case
def marks_stay_in_columns(open):
    p = open('a,b\n"x\u202ey",z\n', "a.csv", page=File)
    same("in the columns", (p.js(MARKS), p.text("pre.agv > i")[0]), (["202e"], "a           b"))
    same("which stay lined up", p.js("document.querySelectorAll('pre.agv i')[1].textContent"), "x\u202ey  z")
    p.key("e")
    same("as written", (p.js(MARKS), copied(p, "document.querySelectorAll('pre.agv i')[1]")), (["202e"], '"x\u202ey",z'))


@case
def names_in_a_diff_page_are_spelled_out(open):
    p = open("diff --git a/a.c b/a.c\n+1\ndiff --git a/a\ufe0f.c b/a\ufe0f.c\n+2\n", "a.diff", page=File)
    same("by the name that shows", p.js("V.go('a\\\\u{fe0f}.c')")["text"], "2 of 2: a\ufe0f.c")
    p.js("V.post()")
    p.settle()
    same("the strip", p.js("V.partName.textContent"), "a\\u{fe0f}.c")


@case
def find_in_columns_under_a_blank_line(open):
    p = open("\nname,why\nab,x\nab,y\n", "a.csv", page=File)
    p.key("/")
    p.type("ab")
    p.tab.wait_for_timeout(200)
    p.settle()
    same("the count", (p.text(".agv-count"), p.js("CSS.highlights.get('agv')?.size")), (["1 of 2"], 2))


@case
def marks_stay_in_a_record_laid_out(open):
    p = open('{"a":"x\u2067y","b":1}\n', "a.jsonl", page=File)
    p.key("e")
    same("a record laid out", (p.js(MARKS), copied(p, "document.querySelector('pre.agv i')")), (["2067"], '{\n  "a": "x\u2067y",\n  "b": 1\n}'))


@case
def marks_in_a_review_of_a_diff(open):
    text = patch(("a.c", 9, [5])).replace("a.c 5 new", "a.c \u202e5 new")
    p = open(text, "/p.diff", kind="diff", path="git diff")
    same("in a diff", (p.js(MARKS), reads(p, "a.c \u202e5 new")), (["202e"], "a.c 5 new"))
    p.click("bdi[data-u]")
    p.type("why?")
    p.key("Meta+Enter")
    same("a note on that line", places(p), [("a.c", "new", 5, 5, "why?")])
    # A program can write a note too, which the user then sends as their own.
    p.ask("review.note", anchor={"path": "a.c", "side": "new", "lines": {"first": 7, "last": 7}}, text="no \u202eyes")
    same("the text of a note", (p.js("[...document.querySelectorAll('.agv-mine bdi')].map(e => e.dataset.u)"), p.js("[...document.querySelectorAll('.agv-mine')].map(e => e.textContent)")), (["202e"], ["why?", "no \u202eyes"]))


@case
def marks_in_a_review_of_markdown(open):
    p = open("# A\u202eB\n\none \u202etwo\n\n```c\nint \u2066x;\n```\n", "/plan.md", cards=[{"kind": "remark", "text": "see \u202ethis", "lines": "3"}])
    same("in markdown and a card", sorted(p.js(MARKS)), ["202e", "202e", "202e", "2066"])
    same("the order", reads(p, "one \u202etwo"), "one two")
    same("a heading in the strip", p.text(".agv-parts .agv-name"), ["A\\u{202e}B"])


STRIP = """(() => { const b = e => e.getBoundingClientRect(), name = b(V.partName.parentElement), own = b(V.partName.lastChild)
  return { whole: own.left >= name.left - 1 && own.right <= name.right + 1, words: [...V.bar.querySelectorAll('.agv-word')].some(e => e.offsetWidth), left: b(V.bWrap.label).width > 0, out: Math.round(b(R.submit).right) <= innerWidth - 8 } })()"""


@case
def the_strip_keeps_the_name_of_the_file(open):
    p = diff(open, ("README.md", 60, [5, 20, 40]), ("src/some/deep/folder/with/a_name_of_a_file.c", 9, [4]), ("x/" + "long" * 20 + ".c", 9, [4]))
    seen = {}
    for width in (1400, 820, 700, 560, 1400):
        p.tab.set_viewport_size({"width": width, "height": 600})
        p.settle()
        seen[width] = p.js(STRIP)
        assert seen[width]["whole"] and seen[width]["out"], (width, seen[width])
    same("the words when there is room", (seen[1400]["words"], seen[1400]["left"]), (True, True))
    same("and not when there is none", (seen[560]["words"], seen[560]["left"]), (False, False))
    # What shows from width to width: all words, none at the right, none at the left with a short place among the changes, and no place.
    steps = []
    for width in (1400, *range(900, 540, -10)):
        p.tab.set_viewport_size({"width": width, "height": 600})
        p.settle()
        got, count = p.js(STRIP), p.js("V.count.offsetWidth && getComputedStyle(V.count, '::after').content")
        assert got["whole"] and got["out"], (width, got)
        steps.append([(True, True, "none"), (False, True, "none"), (False, False, '"1/5"'), (False, False, 0)].index((got["words"], got["left"], count)))
    assert steps == sorted(steps) and {0, 1, 2} <= set(steps), steps
    p.tab.set_viewport_size({"width": 820, "height": 600})
    p.settle()
    same("the place in a tooltip", p.js("V.bNext.title"), "Next change (])\nchange 1 of 5")
    same("the tooltip of a file without a folder", p.js("V.bParts.title"), "README.md\nFiles (f)")
    p.key("J")
    same("a file in a folder", {k: v for k, v in p.js(STRIP).items() if k in ("whole", "out")}, {"whole": True, "out": True})
    same("the tooltip", p.js("V.bParts.title"), "src/some/deep/folder/with/a_name_of_a_file.c\nFiles (f)")
    # A longer name than agterm gives room to is cut, and pushes nothing out of the strip.
    p.key("J")
    got = p.js(STRIP)
    same("a very long name", (got["whole"], got["words"], got["out"]), (False, False, True))
    # The question of a key leaves the strip as it is.
    p.key("K", "K")
    was = p.js("V.bar.className")
    p.key("Shift+Q")
    same("a question", (p.js("V.bar.className"), len(p.text(".agv-asked"))), (was + " agv-asks", 1))
    p.key("J")
    same("and after it", (p.js(STRIP)["whole"], p.js(STRIP)["out"]), (True, True))


@case
def a_diff_leaves_out_what_did_not_change(open):
    p = diff(open, ("a.c", 40, [10]))
    same("all lines", (len(p.js(SHOWN)), p.js(STRIPS)), (41, []))
    p.key("v")
    same("only the change", (p.js(SHOWN)[0], p.js(SHOWN)[-1], p.js(STRIPS)), ("a.c 7", "a.c 13", [6, 27]))
    # A line with a note comes back, and never hides.
    p.ask("review.note", anchor={"path": "a.c", "side": "new", "lines": {"first": 30, "last": 30}}, text="here")
    same("around a note", p.js(STRIPS), [6, 16, 10])
    # The line was not changed, so its row stands for the new side.
    WHERE = "[...document.querySelectorAll('.agv-where')].map(e => e.textContent)"
    p.ask("review.note", anchor={"path": "a.c", "side": "old", "lines": {"first": 30, "last": 30}}, text="there")
    same("which side is meant", p.js(WHERE), ["", "old line 30"])
    p.ask("review.note", anchor={"path": "a.c", "side": "old", "lines": {"first": 30, "last": 30}}, text="")
    p.spot(at_row("a.c 30"))
    p.click("s[data-own]")
    same("a strip that was opened", p.js(STRIPS), [16, 10])
    p.key("v")
    same("all of it again", (len(p.js(SHOWN)), p.js(STRIPS)), (41, []))
    p.key("v")
    same("and none is open now", p.js(STRIPS), [6, 16, 10])


@case
def a_note_is_on_the_run_of_changed_lines(open):
    p = diff(open, ("a.c", 30, [5, 6, 12]))
    x, y = p.spot(at_row("a.c 6 new"))
    left = p.js("(() => { const e = document.querySelector('section:not([hidden]) i.a'); return e.getBoundingClientRect().left + parseFloat(getComputedStyle(e).paddingLeft) })()")
    p.tab.mouse.click(left - 10, y)
    p.settle()
    p.type("one note")
    p.key("Meta+Enter")
    p.click(at_row("a.c 12 old"))
    p.type("a line")
    p.key("Meta+Enter")
    p.key("c")
    p.type("by key")
    p.key("Meta+Enter")
    p.key("j", "j", "c")
    same("no run at an unchanged line", (p.js(CURRENT), p.editor()), (["a.c 13"], None))
    p.key("Shift+A")
    p.type("all")
    p.key("Meta+Enter")
    same("marks beside all lines of a note", p.js("[...document.querySelectorAll('i[data-noted]')].map(e => e.dataset.l.replace(/ +/g, ''))"), ["5+", "6+", "12-"])
    same("the notes", places(p), [("a.c", None, None, None, "all"), ("a.c", "new", 5, 6, "one note"), ("a.c", "old", 12, 12, "a lineby key")])


SIZES = """[...document.querySelectorAll('.agv-row')].map(e => {
  const b = e.getBoundingClientRect(), n = e.querySelector('.agv-name'), css = getComputedStyle(n)
  return [b.height, parseFloat(css.fontSize), n.scrollHeight <= Math.ceil(b.height), document.elementFromPoint(b.left + 60, b.top + b.height - 2)?.closest('.agv-row') === e]
})"""


@case
def the_list_of_files_has_the_size_of_the_sidebar(open):
    p = diff(open, *((f"f{n}.c", 9, [5]) for n in range(9)))
    p.key("Tab")
    for size in (9, 13, 20):
        # The list is open meanwhile.
        p.size(size)
        same(f"the rows at {size}", p.js(SIZES), [[size + 10, size, True, True]] * 9)
        same("the filter", p.js("[parseFloat(getComputedStyle(V.filter).fontSize), V.filter.offsetHeight]"), [size, size + 12])
    p.key("ArrowDown", "Enter")
    same("the file of the next row", p.js(FILE), "f1.c")
    p.key("Tab")
    p.click(".agv-row:nth-child(9)")
    same("the file of the last row", p.js(FILE), "f8.c")
    # Another list has its own size.
    p.click(at_row("f8.c 7"))
    p.type("mine")
    p.key("Meta+Enter", "m")
    same("the list of the notes", [r[:2] for r in p.js(SIZES)], [[22, 12]])


@case
def going_to_another_file_saves_the_open_note(open):
    p = diff(open, ("a.c", 9, [5]), ("b.c", 9, [4]))
    p.click(at_row("a.c 7"))
    p.type("mine")
    # A command has the app close the note first.
    same("asked to leave", (p.js("V.go('b.c')"), p.js("V.change(1)"), p.js("V.go('x')")), ({"error": "leave"}, {"error": "leave"}, {"error": "no file x"}))
    p.click("button[aria-label*='Next change'], button[title*='Next change']")
    same("the other file", (p.js(FILE), p.editor()), ("b.c", None))
    same("the note", places(p), [("a.c", "new", 7, 7, "mine")])
    # Its count is in the list, where a click opens a file.
    p.key("Tab")
    same("the list", [t.split() for t in p.text(".agv-row")], [["M", "a.c", "1"], ["M", "b.c"]])
    p.click(".agv-row")
    same("the picked file", p.js(FILE), "a.c")
    # A note picked from the list takes the change along.
    p.ask("review.note", anchor={"path": "b.c", "side": "new", "lines": {"first": 8, "last": 8}}, text="far")
    p.key("m")
    p.click(".agv-row:nth-of-type(2)")
    same("its file and change", (p.js(FILE), p.js("V.cur")), ("b.c", 2))
    p.key("K")
    # A page that comes back with a note open shows that one.
    p.key("J")
    p.click(at_row("b.c 7"))
    p.js("D.start(true, '', 0)()")
    same("the open note", (p.js(FILE), p.editor() is not None), ("b.c", True))
    p.key("Escape")
    p.key("K")
    # Refused text stays, and so does the file.
    p.click(at_row("a.c 7"))
    p.js("document.querySelector('.agv-editor textarea').value = 'x'.repeat(70000)")
    p.type("y")
    p.click("button[aria-label*='Next change'], button[title*='Next change']")
    same("still here", (p.js(FILE), p.editor() is not None), ("a.c", True))


@case
def cards_of_a_diff_stand_in_their_file(open):
    card = {"kind": "remark", "text": "look", "side": "old"}
    p = diff(open, ("a.c", 30, [5]), ("b.c", 30, [20]), cards=[{**card, "path": "b.c", "lines": "20"}, {"kind": "remark", "text": "whole", "path": "a.c", "lines": None}])
    same("the card of the open file", p.js("[...document.querySelectorAll('.agv-item')].filter(e => e.offsetHeight).map(e => e.dataset.key)"), ["A2"])
    p.key("J")
    same("under its line", p.text(at_row("b.c 20 old") + "/following-sibling::*[1][contains(@class,'agv-item')]")[0].count("look"), 1)
    # Find goes on into the other file.
    p.key("/")
    p.type("a.c 29")
    p.key("Enter")
    same("found in the other file", p.js(FILE), "a.c")
    # A page that is loaded again asks Find before it knows where it was.
    again = "(to => { V.go(to); D.file.el.hidden = true; V.cur = 0; D.start(true, to, 0)(); return D.files.filter(f => !f.el.hidden).map(f => f.path + ' ' + V.cur) })"
    same("one file at a time, with its change", [p.js(f"{again}('{f}')") for f in ("a.c", "b.c")], [["a.c 1"], ["b.c 2"]])


def drawn(open, body, cards=None, head="", **more):
    """A review of an HTML page as it looks. Its first line is the doctype with the head."""
    return open(f"<!doctype html><html><head>{head}</head><body>\n{body}\n</body></html>\n", "/page.html", cards=cards, kind="html", **more)


def inside(p, what):
    """Something of the document in the frame, as `f`."""
    return p.js("(f => " + what + ")(document.querySelector('iframe').contentDocument)")


def over(p, at, y=None):
    """The point of the page over an element in the frame."""
    box = p.js(f"H.rect(document.querySelector('iframe').contentDocument.querySelector({json.dumps(at)}))")
    x, y = box["left"] + min(box["width"] / 2, 30), box["top"] + (box["height"] / 2 if y is None else y)
    assert 30 <= y < p.js("innerHeight"), f"{at} is out of view at {y}"
    return x, y


def press(p, at, **how):
    p.tab.mouse.click(*over(p, at), **how)
    p.settle()


SIDE = "getComputedStyle(document.documentElement).getPropertyValue('--agterm-sidebar-background')"


@case
def a_review_takes_a_new_tint_at_once(open):
    p = open(PLAN, "/plan.md")
    p.tint(5)
    p.click("p")
    p.type("half")
    seen = []
    for tint in (9, 1, 5):
        p.tint(tint)
        seen.append(p.js(SIDE))
    same("three colors", (len(set(seen)), all(len(c) == 7 and c[0] == "#" for c in seen)), (3, True))
    same("the open note", p.editor(), ["half", True])


@case
def a_reviewed_page_takes_a_new_tint_at_once(open):
    p = drawn(open, "<p id=a>one</p><p id=b>two</p>", head="<style>#a{color:var(--agterm-sidebar-background)}</style>")
    color = "f.defaultView.getComputedStyle(f.querySelector('#a')).color"
    p.js("document.querySelector('iframe').contentDocument.marked = 1")
    seen, sheets = [], []
    for tint in (9, 1, 5):
        p.tint(tint)
        side = p.js(SIDE)
        seen.append(inside(p, color))
        same("the color in the frame", seen[-1], "rgb(%d, %d, %d)" % tuple(bytes.fromhex(side[1:])))
        sheets.append(inside(p, "f.querySelectorAll('style').length"))
    same("three colors, one sheet of the app, and the same document", (len(set(seen)), sheets, inside(p, "f.marked")), (3, [2, 2, 2], 1))


NOW = "[...f.querySelectorAll('[data-agterm-cur]')].map(e => e.id)"


@case
def a_page_takes_notes_on_its_elements(open):
    p = drawn(open, "<!-- <p> -->\n<div id=box>\n<p id=one>first <b id=bold>word</b>\n<p id=two>second\n</p></div><ul style='margin-top:200px'><li id=a>a</li><li id=b>b\n</li></ul>", head="<style>b::after{content:'<p>'}</style>")
    same("the page fills the view", p.js("(b => [b.top, b.right, b.bottom])(document.querySelector('iframe').getBoundingClientRect())"), [30, 824, 600])
    press(p, "#two")
    same("the open note", (p.editor(), p.js("document.querySelector('textarea').placeholder")), (["", True], "note for this element"))
    p.type("why?")
    p.key("Meta+Enter")
    same("what the page said", p.did(), ["write", "save"])
    press(p, "#bold")
    p.type("bold")
    p.key("Meta+Enter")
    press(p, "#b")
    p.type("b")
    p.key("Meta+Enter")
    same("the app's notes", [(n["anchor"]["lines"], n["text"]) for n in p.ask("review.show")["review"]["draft"]["notes"]],
         [({"first": 4, "last": 4}, "bold"), ({"first": 5, "last": 6}, "why?"), ({"first": 6, "last": 7}, "b")])
    same("the notes say their lines", p.text(".agv-where"), ["line 4", "lines 5-6", "lines 6-7"])
    # The last one was written first: the keys and the list go by the page.
    p.key("Home", "n")
    seen = [p.text(".agv-item.agv-cur .agv-mine")[0]]
    for k in "nnp":
        p.key(k)
        seen.append(p.text(".agv-item.agv-cur .agv-mine")[0])
    p.key("m")
    same("the way through the notes", (seen, [r.split("\n")[1] for r in p.text(".agv-row")]), (["bold", "why?", "b", "why?"], ["bold", "why?", "b"]))
    p.key("Escape")
    # The one for the element that the keys are on comes first.
    p.key("Home", "j", "j", "j")
    same("where the keys are", inside(p, NOW), ["b"])
    p.key("n")
    same("its own note", p.text(".agv-item.agv-cur .agv-mine"), ["b"])
    # Each stands under its element, and has a mark at the edge.
    tops = p.js("[...document.querySelectorAll('.agv-box')].map(s => Math.round(s.getBoundingClientRect().top - H.rect(s.of).bottom))")
    assert len(tops) == 3 and all(t >= 0 for t in tops), tops
    same("the marks at the edge", p.js("document.querySelectorAll('.agv-rail i').length"), 3)
    p.key("A")
    p.type("all")
    same("on the whole page", p.js("document.querySelector('textarea').placeholder"), "note for the whole page")
    p.key("Escape")
    p.key("s")
    same("hidden notes", (p.js("[...document.querySelectorAll('.agv-box')].filter(s => s.offsetHeight).length"), inside(p, "f.querySelectorAll('[data-agterm-hidden]').length")), (0, 3))


@case
def the_mouse_between_blocks_leaves_the_keys(open):
    p = drawn(open, "<main id=main>\n" + "".join(f"<p id=p{n}>text {n}</p>\n" for n in range(1, 9)) + "</main>\n<p id=end style='margin-top:1500px'>end</p>")
    gap = lambda: (p.tab.mouse.move(400, 595), p.tab.mouse.move(*over(p, "#p3", -6)), p.settle())
    p.key("j", "j")
    same("where the keys are", inside(p, NOW), ["p2"])
    gap()
    same("under the mouse", inside(p, NOW), ["main"])
    p.key("j")
    same("down", inside(p, NOW), ["p3"])
    gap()
    p.key("k")
    same("up", inside(p, NOW), ["p2"])
    gap()
    p.key("a")
    p.type("all")
    p.key("Meta+Enter")
    same("the note", list(p.notes()), [11])
    p.key("p", "Home", "j")
    gap()
    p.tab.mouse.move(*over(p, "#p2"))
    p.settle()
    p.key("a")
    p.type("two")
    p.key("Meta+Enter")
    same("back on the block", p.notes(), {11: "all", 4: "two"})
    p.key("Home")
    gap()
    p.tab.mouse.wheel(0, 700)
    p.settle()
    assert "main" not in inside(p, NOW), "what was scrolled away is still where a note goes"
    p.key("Home")
    # The note on a block comes before the one on what is around it.
    p.key("Home", "j", "n")
    same("from a block with a note", p.text(".agv-item.agv-cur .agv-mine"), ["two"])
    p.key("n")
    same("and then", p.text(".agv-item.agv-cur .agv-mine"), ["all"])
    # And back from the next block it is the nearest too, not the one at the end.
    p.key("End", "a")
    p.type("last")
    p.key("Meta+Enter", "Home", "j", "j", "p")
    same("back from the next block", p.text(".agv-item.agv-cur .agv-mine"), ["two"])
    p.key("Home", "p")
    same("around the end", p.text(".agv-item.agv-cur .agv-mine"), ["last"])
    # A script's note further up leaves the open one alone.
    p.key("Home")
    press(p, "#p7")
    p.type("abc")
    p.key("ArrowLeft")
    p.ask("review.note", anchor={"lines": {"first": 5, "last": 5}}, text="from a script")
    same("the open note", (p.editor(), p.js("document.activeElement.selectionStart")), (["abc", True], 2))
    p.key("Escape")


@case
def cards_of_a_page_stand_where_they_can(open):
    text = "<header id=bar style='position:fixed;top:0;left:0;right:0;height:60px;background:#eee'><ul><li id=menu>menu</li></ul></header>\n<div style='margin-top:80px'>\n<p id=one>one</p>\n</div>\n<section id=wide>\ntext\n<p id=two>two</p>\n</section>\n<p id=no style='display:none'>\nno</p>\n<h2 id=far style='margin-top:900px'>far</h2>" + "<p>more</p>" * 80
    p = drawn(open, text, cards=[{"kind": "question", "text": "Late?", "lines": "12"}, {"kind": "question", "text": "Early?", "lines": "4"}, {"kind": "remark", "text": "first\n\nsecond", "lines": "7"}, {"kind": "remark", "text": "hidden", "lines": "10-11"}, {"kind": "remark", "text": "all", "lines": None}])
    at = lambda key: p.js(f"(s => [s.of?.id ?? '', Math.round(s.getBoundingClientRect().top)])(document.querySelector('[data-key={key}]').closest('.agv-box'))")
    same("the innermost element around the line", at("A3")[0], "wide")
    same("without an element that shows, one under the other", (at("A5"), at("A4")), (["", 38], ["", 77]))
    same("the order", p.js("[...document.querySelectorAll('.agv-card')].map(e => e.dataset.key)"), ["A5", "A2", "A3", "A4", "A1"])
    p.key("u")
    same("the first question", p.js(CARD), "A2")
    p.key("Escape")
    # The menu that stays on screen is not where one reads.
    p.key("Home", " ")
    now = inside(p, "(e => [e.id, e.getBoundingClientRect().top])(f.querySelector('[data-agterm-cur]'))")
    assert now[0] != "menu" and now[1] >= 59, now
    # And the part one is in is the one under it.
    p.tab.mouse.move(400, 400)
    p.tab.mouse.wheel(0, inside(p, "f.getElementById('far').getBoundingClientRect().top - 80"))
    p.settle()
    same("the heading under the menu", (inside(p, "Math.round(f.getElementById('far').getBoundingClientRect().top)"), p.text("button.agv-parts")[0].split("\n")[0]), (80, "far"))
    # From the last block of an element its own card is the next.
    p.key("Home")
    press(p, "#two")
    p.key("Escape", "Tab")
    same("the card of the element around it", p.js(CARD), "A3")
    p.key("Escape", "Home", "j")
    p.click(card("A3"))
    same("the first click opens what is cut short", (p.editor(), p.js(CARD)), (None, "A3"))
    p.click(card("A3"))
    same("the second one replies", p.editor(), ["", True])
    p.key("Escape")


def sections(open, before, after, move):
    """The heading in the bar after `]`, after `move`, after `]` again and at the end."""
    text = "".join(f"<h2 id=h{n}>H{n}</h2>\n" + "<p>text</p>\n" * 12 for n in range(1, 5))
    p = drawn(open, before + text + after, head="<style>body{margin:0}h2,p{font:16px/18px sans-serif;margin:16px 0}</style>")
    seen = []
    for do in [lambda: p.key("]"), lambda: move(p), lambda: p.key("]"), lambda: p.key("End")]:
        do()
        seen.append(p.text("button.agv-parts")[0].split("\n")[0])
    return seen


@case
def headings_of_a_page_that_scrolls_in_a_box(open):
    # By the steps down the page has left the first heading behind, and `]` goes on from there.
    same("the headings", sections(open, "<main style='height:560px;overflow:auto'>", "</main>", lambda p: p.key(*["j"] * 34)), ["H1", "H2", "H3", "H3"])


@case
def headings_of_a_page_under_a_bar(open):
    def move(p):
        p.tab.mouse.move(400, 400)
        p.tab.mouse.wheel(0, 30)
        p.settle()
        assert 7 < inside(p, "f.getElementById('h1').getBoundingClientRect().top") < 60, "the first heading is not under the bar"

    same("the headings", sections(open, "<header style='position:fixed;top:0;left:0;right:0;height:60px;background:#eee'>bar</header><div style='padding-top:70px'>", "</div>", move), ["H1", "H1", "H2", "H3"])


@case
def headings_of_a_page_over_a_backdrop(open):
    # What fills the page is no bar, and shows at the top of this one.
    same("the headings", sections(open, "<div style='position:fixed;inset:0;background:#eee;z-index:-1'></div><div style='margin-top:70px'>", "</div>", lambda p: None), ["H1", "H1", "H2", "H3"])


@case
def marks_beside_a_drawn_page(open):
    p = drawn(open, "<h1>A\u202eB</h1>\n<p id=one>one \u202etwo</p>", cards=[{"kind": "remark", "text": "see \u202ethis", "lines": "3"}])
    p.ask("review.note", anchor={"lines": {"first": 3, "last": 3}}, text="no \u202eyes")
    same("in the card and the note", p.js("[...document.querySelectorAll('bdi[data-u]')].map(e => e.parentElement.closest('.agv-mine,.agv-text').className.split(' ')[0]).sort()"), ["agv-mine", "agv-text"])
    same("the page is as a browser has it", inside(p, "[f.querySelectorAll('bdi').length, f.querySelector('#one').textContent]"), [0, "one \u202etwo"])
    p.click("button.agv-parts")
    same("the strip and the list", (p.js("V.partName.textContent"), p.text(".agv-row")), ("A\\u{202e}B", ["1\nA\\u{202e}B"]))


@case
def keys_go_through_a_page(open):
    p = drawn(open, "<h1 id=h data-n=Another>Head</h1>\n<p id=one>one</p>\n<div><p id=two>two</p></div>\n<p id=no style='display:none'>no</p>\n<h2 id=far style='margin-top:1500px'>Far</h2>\n<p id=last>last</p>",
              cards=[{"kind": "question", "text": "Which?", "lines": "3", "options": [{"label": "One"}, {"label": "Two"}]}, {"kind": "remark", "text": "On all of it", "lines": None}, {"kind": "remark", "text": "Nobody sees it", "lines": "5"}])
    same("a card shows a line until it is in use", p.text(card("A1"))[0].count("\n"), 0)
    p.click(card("A1"))
    same("the first click opens it", (p.editor(), p.js(CARD), p.text(card("A1"))[0].count("\n") > 0), (None, "A1", True))
    p.key("Home")
    seen = []
    for _ in range(9):
        p.key("j")
        seen.append(p.js(CARD) or inside(p, NOW)[0])
    same("the way down", seen, ["one", "A1", "A1", "two", "far", "last", "last", "last", "last"])
    assert inside(p, "f.defaultView.scrollY") > 900, "the page scrolls to the element"
    p.key("[")
    same("back to the first heading", (inside(p, NOW), inside(p, "f.defaultView.scrollY < 30")), (["h"], True))
    p.click("button.agv-parts")
    same("the headings", p.text(".agv-row"), ["1\nHead", "2\nFar"])
    same("the strip", (p.js("V.partName.textContent"), p.js("V.bParts.title")), ("Head", "Head\nHeadings (f)"))
    p.key("Escape")
    p.click(card("A1", 1))
    same("the pick", p.replies(), {"A1": (["Two"], "")})
    p.key("End")
    assert inside(p, "f.defaultView.scrollY") > 900, "End"
    p.key("Home")
    same("Home", inside(p, "f.defaultView.scrollY"), 0)
    p.tab.mouse.move(400, 400)
    p.tab.mouse.wheel(0, 200)
    p.settle()
    same("the wheel", inside(p, "f.defaultView.scrollY"), 200)


BREAKS = """<a id=top href=http://out.test/top target=_top>top</a> <a id=blank href=http://out.test/blank target=_blank>blank</a> <a id=js href="javascript:top.broke='link'">js</a> <a id=ping href=#x ping=http://out.test/ping>ping</a>
<form action=http://out.test/form target=_top><input id=field autofocus name=getBoundingClientRect><input name=closest><input name=dataset><button id=send>send</button></form>
<script>top.broke = 'script'; parent.webkit.messageHandlers.agterm.postMessage({review: {do: 'submit', asks: false}}); window.agterm?.request('review.submit'); fetch('http://out.test/fetch')</script>
<img id=pic src=x onerror="top.broke='onerror'"><img src=http://out.test/pic><svg onload="top.broke='svg'"><image href=http://out.test/svg /></svg>
<p id=styled style="background:url(http://out.test/css)">text</p><style>@import url(http://out.test/import);@font-face{font-family:x;src:url(http://out.test/font)}#styled{font-family:x}</style>
<link rel=stylesheet href=http://out.test/sheet><link rel=preload as=image href=http://out.test/preload><svg><p><![CDATA[><link rel=preconnect href=http://127.0.0.1:%d><link/&#32;preconnect href=http://127.0.0.1:%d>]]></svg>
<iframe src=http://out.test/frame></iframe><iframe id=inner srcdoc="<script>top.broke='srcdoc'</script>"></iframe><iframe srcdoc="&lt;link rel=preconnect href=http://127.0.0.1:%d&gt;"></iframe><object data=http://out.test/object></object><embed src=http://out.test/embed>
<iframe src="javascript:top.broke='js'"></iframe><video autoplay src=http://out.test/video></video><audio src=http://out.test/audio autoplay></audio>
<p id=forged data-agterm-anchor=0>forged</p><img name=querySelectorAll><img name=body><form name=documentElement></form>
<div class="agv agv-item" data-key=A1>not a card</div><div class=agv-stage data-a=1,1,1,1>x</div>"""


@case
def a_page_cannot_break_out(open):
    with socket.socket() as near, socket.socket() as nested:
        for s in (near, nested):
            s.bind(("127.0.0.1", 0))
            s.listen(8)
            s.settimeout(0.1)

        def calls():
            """Who was connected to: by the tags of the page, and by those of a frame in it."""
            who = set()
            for name, s in (("near", near), ("nested", nested)):
                with contextlib.suppress(TimeoutError):
                    while True:
                        s.accept()[0].close()
                        who.add(name)
            return who

        # What a browser takes out of the `svg` has no mark of ours, and claims the numbers of all that follows.
        claims = "".join(f"<p class=claims data-agterm-anchor={n}>" for n in range(99))
        text = f"<svg width=0 height=0><template></svg><div style='height:0;overflow:hidden'>{claims}</div></template></svg>" + BREAKS % (near.getsockname()[1], near.getsockname()[1], nested.getsockname()[1])
        head = "<meta http-equiv=refresh content='0;url=http://out.test/refresh'><base href=http://out.test/ target=_top>"
        p, opened = drawn(open, text, head=head), []
        p.tab.on("dialog", lambda d: opened.append(d.message))
        same("the frame", p.js("(f => [f.getAttribute('sandbox'), f.tabIndex])(document.querySelector('iframe'))"), ["allow-same-origin", -1])
        same("the number it gave itself", inside(p, "(all => [all.length, all.filter(e => H.has(e)).length])([...f.getElementsByClassName('claims')])"), [99, 0])
        same("the forged one", p.js("H.range(document.querySelector('iframe').contentDocument.querySelector('#forged'))[0]"), 2 + text[: text.index("id=forged")].count("\n"))
        # A key can reach what no click does.
        p.key("Tab", "Enter", "Tab", "Enter", "Space")
        press(p, "#styled")
        p.key("Escape")
        for at in ["#top", "#blank", "#js", "#ping", "#send"]:
            press(p, at)
            p.tab.keyboard.down('Meta')
            press(p, at)
            p.tab.keyboard.up('Meta')
            p.key("Escape")
        p.tab.wait_for_timeout(1200)  # for the refresh
        # The pictures of WebKit's own media buttons are blobs, which no page makes without a script.
        out = [u for u in p.asked if u != "http://page.test/" and not u.startswith(("data:", "about:", "blob:"))]
        same("what it asked for", (out, calls()), ([], set()))
        same("where the page is", (p.tab.url, p.js("window.broke ?? null"), opened, len(p.tab.context.pages)), ("http://page.test/", None, [], 1))
        same("what it told the app", {m for m in p.did() + [m["do"] for m in p.first]} - {"write", "undo", "key"}, set())
        same("the review", p.ask("review.show")["review"]["draft"], {"notes": [], "replies": {}, "revision": 0})
        assert inside(p, "f.activeElement.tagName") == "BODY", "the frame took the keyboard"

        # The same page with nothing around it does all that, so the silence above says something.
        tab, asked = p.tab.context.browser.new_page(), []
        tab.on("request", lambda r: asked.append(r.url))
        tab.add_init_script("window.webkit = {messageHandlers: {agterm: {postMessage: () => window.told = true}}}")
        tab.route("**/*", lambda route: route.abort())
        tab.route("http://page.test/", lambda route: route.fulfill(body=text, content_type="text/html"))
        tab.goto("http://page.test/", wait_until="commit")
        want, loud, near_by = {"fetch", "pic", "css", "import", "sheet", "frame", "object", "embed", "video"}, set(), set()
        for _ in range(100):
            loud, near_by = {u.rsplit("/", 1)[1] for u in asked if "out.test" in u}, near_by | calls()
            if loud >= want and len(near_by) == 2 and tab.evaluate("window.broke && window.told"):
                break
            tab.wait_for_timeout(100)
        assert loud >= want and len(near_by) == 2 and tab.evaluate("window.broke && window.told"), (loud, near_by)
        tab.close()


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
    p = open('name,why\nab,"x, y"\nabcdef,z\n', "try.csv", page=File)
    same("the columns", p.text("pre.agv > i"), ["name    why", "ab      x, y", "abcdef  z"])
    same("the bar", p.text(".agv-bar button[aria-pressed=true]:not([hidden])"), ["Columns"])
    p.key("e", "w", "/")
    p.type("ab")
    p.tab.wait_for_timeout(200)
    p.settle()
    same("as it was written", (p.text("pre.agv > i")[1], p.text(".agv-count"), p.js("document.body.className")), ('ab,"x, y"', ["1 of 2"], "wrap"))


TABLE = "id,name\n" + "".join(f'{n},"name, {n}"\n' for n in range(2, 201))
RECORDS = "".join(json.dumps({"id": n, "of": [n]}) + "\n" for n in range(1, 101))
UNDER = "[...document.querySelectorAll('pre.agv>.agv-item')].map(e => { const l = e.previousElementSibling, i = [...document.querySelectorAll('pre.agv>i')].indexOf(l) + 1; return [i, Math.round(e.getBoundingClientRect().top) >= Math.round(l.getBoundingClientRect().bottom)] })"
ROWS = "[...document.querySelectorAll('pre.agv>i')]"
ROW = ROWS + ".indexOf(document.querySelector('pre.agv>i.agv-cur')) + 1"
CLEAR = "(at => { const b = document.querySelector(at).getBoundingClientRect(); return b.top >= V.head.getBoundingClientRect().bottom && b.bottom <= innerHeight })"
CUR = "('pre.agv>i.agv-cur')"


@case
def a_note_keeps_its_line_in_columns_and_as_written(open):
    p = open(TABLE, "/try.csv")
    same("it opens in columns", (p.text(line(3)), p.text(".agv-bar button[aria-pressed=true]:not([hidden])")), (["3    name, 3"], ["Wrap", "Columns"]))
    p.click(line(3))
    p.type("in columns")
    p.key("Meta+Enter")
    same("the note", (p.notes(), p.js(UNDER)), ({3: "in columns"}, [[3, True]]))
    p.key("e")
    same("as written", (p.text(line(3)), p.notes(), p.js(UNDER)), (['3,"name, 3"'], {3: "in columns"}, [[3, True]]))
    p.click(line(5))
    p.type("as wri")
    # The button changes the form under the open note, which goes on.
    p.click(".agv-bar button[title^='Line up']")
    p.type("tten")
    same("while it is open", (p.text(line(5)), p.editor(), p.js(UNDER)), (["5    name, 5"], ["as written", True], [[3, True], [5, True]]))
    p.key("Meta+Enter")
    same("both", p.notes(), {3: "in columns", 5: "as written"})
    p.note(200, "the last")
    p.note(1, "the first")
    same("by a command", p.js(UNDER), [[1, True], [3, True], [5, True], [200, True]])


@case
def a_note_stands_under_the_whole_record(open):
    p = open(RECORDS, "/try.jsonl", cards=[{"kind": "remark", "text": "Why?", "lines": "4"}])
    same("it opens as written", (p.text(line(2)), p.js(UNDER)), (['{"id": 2, "of": [2]}'], [[4, True]]))
    p.key("e")
    same("a record laid out", (p.js(f"document.querySelector('{line(2)}').textContent"), p.js(UNDER)), ('{\n  "id": 2,\n  "of": [\n    2\n  ]\n}', [[4, True]]))
    # A click on any of its rows is on the record.
    x, y = p.spot(line(2))
    low = p.js(f"document.querySelector('{line(2)}').getBoundingClientRect().bottom - 5")
    p.tab.mouse.click(x, low)
    p.settle()
    p.type("two")
    p.key("Meta+Enter")
    same("its note", (p.notes(), p.js(UNDER)), ({2: "two"}, [[2, True], [4, True]]))
    p.key("e")
    same("as written again", (p.text(line(2)), p.js(UNDER)), (['{"id": 2, "of": [2]}'], [[2, True], [4, True]]))
    p.key("e")
    p.js("scrollTo(0, 0)")
    p.tab.mouse.move(5, 5)
    p.settle()
    p.key("Home", "j", "j")
    same("the keys go from record to record", p.js(ROW), 3)
    p.key("j", "j")
    same("and into a card", p.js(CARD), "A1")


@case
def keys_go_under_the_first_row_of_a_table(open):
    p = open(TABLE, "/try.csv")
    p.js("scrollTo(0, 1000)")
    p.settle()
    same("the first row stays", (p.js("V.stuck()"), p.js("V.head.getBoundingClientRect().top")), (True, 30))
    under = p.js(ROWS + ".findIndex((e, n) => n && e.getBoundingClientRect().bottom > V.head.getBoundingClientRect().bottom) + 1")
    p.key("j")
    first = p.js(ROW)
    same("the first row in view", (first, first > 40, p.js(CLEAR + CUR)), (under, True, True))
    p.key("k", "k", "k")
    same("up", (p.js(ROW), p.js(CLEAR + CUR)), (first - 3, True))
    p.did()
    p.click("pre.agv>i.agv-head")
    same("a click on the header while it stays", (p.did(), p.editor(), p.js(ROW)), ([], None, first - 3))
    p.key("PageDown")
    assert p.js(ROW) > first, p.js(ROW)
    p.key("Home")
    same("the top", (p.js(ROW), p.js("scrollY")), (1, 0))
    p.js("scrollTo(0, 1500)")
    p.settle()
    same("the header is not marked as the current line", p.js("getComputedStyle(V.head).background === (() => { const e = document.createElement('i'); e.className = 'agv-head'; V.head.after(e); const b = getComputedStyle(e).background; e.remove(); return b })()"), True)
    p.js("scrollTo(0, 0)")
    p.settle()
    p.click("pre.agv>i.agv-head")
    p.type("the names")
    p.key("Meta+Enter")
    same("a note on the first row", (p.notes(), p.js(UNDER)), ({1: "the names"}, [[1, True]]))
    p.key("s")
    same("a hidden note does not move the header", p.js("V.stuck()"), False)
    p.key("s")
    p.js("scrollTo(0, 1500)")
    p.settle()
    p.key("p")
    same("back to that note", p.js(CLEAR + "('.agv-item')"), True)
    # What the app refuses is said in a strip of its own, and the header stands under that.
    p.note(100, "far")
    p.key("n")
    p.click(".agv-item.agv-cur")
    p.tab.locator(".agv-editor textarea").evaluate("a => { a.setRangeText('é'.repeat(33000)); a.style.maxHeight = '80px' }")
    p.type("!")
    p.key("Meta+Enter")
    same("the strip", (p.js("!R.problem.hidden"), p.js("V.head.getBoundingClientRect().top")), (True, 57))
    p.key("Escape")
    p.js("R.state({items: [], notes: 0, cards: 0, unanswered: 0, open: 0, ask: '', label: '', problem: 'No'})")
    p.js("scrollTo(0, 1000)")
    p.settle()
    p.key("j", "k", "k", "k")
    same("a row under the strip and the header", (p.js("!R.problem.hidden"), p.js(CLEAR + CUR)), (True, True))


@case
def a_high_first_row_is_not_cut(open):
    names = ",".join(f"name{n}" + "x" * 50 for n in range(40)) + "\n"
    p = open(names + "1,2\n" * 200, "/try.csv")
    whole = "(e => e.scrollHeight <= e.clientHeight + 1 && e.getBoundingClientRect().height > innerHeight / 3)(document.querySelector('pre.agv>i'))"
    same("it is whole, and goes with the page", (p.js(whole), p.js("V.head")), (True, None))
    p.js("scrollTo(0, 600)")
    p.settle()
    p.key("w")
    same("in one row it stays in view", (p.js("V.stuck()"), p.js("scrollY < 30")), (False, True))
    p.js("scrollTo(0, 600)")
    p.settle()
    same("over the others", p.js("V.stuck()"), True)
    p.key("w")
    same("and wraps again", p.js("V.head"), None)


@case
def the_first_row_follows_the_size_of_the_window(open):
    p = open(TABLE, "/try.csv")
    size = p.tab.viewport_size
    p.tab.set_viewport_size({"width": size["width"], "height": 48})
    p.settle()
    same("a low window", p.js("V.head"), None)
    p.tab.set_viewport_size(size)
    p.settle()
    same("the window as it was", p.js("V.head === document.querySelector('pre.agv>i')"), True)


@case
def a_record_over_several_lines_stays_as_written(open):
    p = open('id,comment,more\n1,"Hello, Anna,\nplease pay 1,500 now, not later"\n2,"a\n""b"", x","c,\nd",e\n3,"open, x\n44,"Smith, J",y\n5,"q"z,"w"\n', "/try.csv")
    same("the rows", p.text("pre.agv > i"), ["id  comment   more", '1,"Hello, Anna,', 'please pay 1,500 now, not later"', '2,"a', '""b"", x","c,', 'd",e', '3   "open      x', "44  Smith, J  y", '5   "q"z      w'])
    p.note(3, "why now?")
    same("a note on a line of it", p.js(UNDER), [[3, True]])


@case
def a_table_keeps_its_rows_with_any_line_ends(open):
    p = open('id,name\r\n1,Anna\r\n2,"B, b"\r\n3,"a\r\nb, c"\r\n4,d\re\r\n5,Gleb\r\n', "try.csv", page=File)
    same("the rows", [t.rstrip("\n") for t in p.js(ROWS + ".map(e => e.textContent)")], ["id  name", "1   Anna", "2   B, b", '3,"a', 'b, c"', "4   d\ne", "5   Gleb"])


@case
def cells_are_read_and_lined_up_as_in_agterm(open):
    p = open("# what this is and where it comes from\n" + "n" * 90 + ',a\n1,"say ""hi""",x\n22,b,y\n', "/try.csv")
    same("the rows", p.text("pre.agv > i"), ["# what this is and where it comes from", "n" * 90 + "  a", '1   say "hi"  x', "22  b         y"])


@case
def a_column_is_at_most_80_wide(open):
    p = open("n" * 80 + ",a\n" + "m" * 81 + ",b\nx,c\n", "/try.csv")
    same("the rows", p.text("pre.agv > i"), ["n" * 80 + "  a", "m" * 81 + "  b", "x" + " " * 81 + "c"])


@case
def tabs_part_the_cells_of_a_tsv(open):
    p = open('a\tb\n1,5\t"x\ty"\n', "/try.tsv")
    same("the rows", p.js(ROWS + ".map(e => e.textContent)"), ["a    b", "1,5  x\ty"])


@case
def semicolons_part_the_cells_too(open):
    p = open("a;b\n1,5;2\n", "/try.csv")
    same("semicolons, with a comma for the decimals", p.text("pre.agv > i"), ["a    b", "1,5  2"])


@case
def a_laid_out_text_has_a_limit(open):
    size = "document.querySelector('pre.agv').textContent.length"
    wide = ",".join("n" * 60 for _ in range(1000)) + "\n" + ("," * 999 + "\n") * 1000 + "a,b\n"
    p = open(wide, "/try.csv")
    same("a wide table", (2**23 < p.js(size) <= 2**24, p.text(line(1001)), p.text(line(1002))), (True, ["," * 999], ["a" + " " * 61 + "b"]))


@case
def a_laid_out_record_has_a_limit(open):
    deep = "[" * 100 + ",".join(["1"] * 30000) + "]" * 100 + "\n"
    p = open(deep + '{"a":1}\n', "/try.jsonl")
    p.key("e")
    same("a deep record", (p.text(line(1)) == [deep[:-1]], p.js(f"document.querySelector('{line(2)}').textContent")), (True, '{\n  "a": 1\n}'))


@case
def the_cards_of_the_last_record_stay_in_view(open):
    p = open(RECORDS, "/try.jsonl", cards=[{"kind": "remark", "text": "Why?\n\n" * 60, "lines": "100"}])
    p.js("scrollTo(0, document.documentElement.scrollHeight)")
    p.settle()
    at = "document.querySelector('.agv-card').getBoundingClientRect().bottom"
    was = p.js(at)
    p.key("e")
    same("where the card ends", (p.js("V.exp"), abs(p.js(at) - was) < 2), (True, True))


CHANGE = "[...document.querySelectorAll('i[data-on]')].map(e => e.textContent)"


def changes(open, *file):
    """What changed in a file of a Files page."""
    return open(patch(file), "p.txt", page=File, files=True)


@case
def the_changes_of_a_file_open_at_the_first(open):
    p = changes(open, "a.c", 200, [90, 91, 150])
    same("the first change", p.js(CHANGE), ["a.c 90 old", "a.c 91 old", "a.c 90 new", "a.c 91 new"])
    p.spot(at_row("a.c 90 old"))
    same("every line is there", (p.js(f"{SHOWN}.length"), p.js(STRIPS)), (203, []))
    same("both numbers", p.js("['a.c 1', 'a.c 90 old', 'a.c 91 new', 'a.c 200'].map(t => [...document.querySelectorAll('.agv-file i')].find(e => e.textContent === t).dataset.l.trim().split(/ +/).slice(0, 2).join())"),
         ["1,1", "90,-", "91,+", "200,200"])
    same("marked words", p.js("[...new Set([...document.querySelectorAll('.agv-file u')].map(e => e.textContent))]"), ["old", "new"])
    # One file has no list of files, and what is said of it is in the strip of the page.
    p.key("f")
    same("no list", (p.js("V.menu.hidden"), p.js("V.bParts.hidden"), p.js("V.state().parts")), (True, True, 0))
    p.key("w")
    same("wrapped", p.js("document.body.classList.contains('wrap')"), True)


@case
def keys_step_through_the_changes_of_a_file(open):
    p = changes(open, "a.c", 200, [10, 90, 150])
    p.key("]")
    same("the next", (p.js(CHANGE), p.text(".agv-steps span")), (["a.c 90 old", "a.c 90 new"], ["change 2 of 3"]))
    p.spot(at_row("a.c 90 old"))
    p.key("[", "[")
    same("around to the last", p.js(CHANGE)[0], "a.c 150 old")
    same("a step by the command", [p.js(f"V.change({to})") for to in (-1, 1)], [{"text": "2 of 3"}, {"text": "3 of 3"}])
    p.key("]")
    same("and to the first", p.js(CHANGE)[0], "a.c 10 old")
    p.click(".agv-steps button:nth-of-type(2)")
    same("by the mouse", p.js(CHANGE)[0], "a.c 90 old")
    # Scrolled away, it goes on from what is in view.
    p.tab.wait_for_timeout(250)
    p.js("scrollTo(0, document.documentElement.scrollHeight)")
    p.settle()
    p.key("[")
    same("from the end", p.js(CHANGE)[0], "a.c 150 old")
    p.key("/")
    p.type("a.c 40")
    p.tab.wait_for_timeout(200)
    p.key("Enter", "Escape")
    p.key("]")
    same("on from a match", p.js(CHANGE)[0], "a.c 90 old")


@case
def lines_that_do_not_wrap_stay_while_the_edge_of_the_tree_is_dragged(open):
    p = changes(open, "a.c", 200, [90, 150])
    p.key("]")
    before = p.js("scrollY")
    for width in (640, 420, 700, 824):  # the web view as the tree beside it leaves it
        p.tab.set_viewport_size({"width": width, "height": 600})
        p.settle()
        p.spot(at_row("a.c 150 old"))
    same("where it was", (p.js("scrollY"), p.js(CHANGE)), (before, ["a.c 150 old", "a.c 150 new"]))
    p.key("[")
    same("the keys go on", p.js(CHANGE), ["a.c 90 old", "a.c 90 new"])


WORDS = "word " * 60
# The first block in view under the bar, and the letter at the top of the view.
UPPER = """(() => {
  const e = [...document.querySelectorAll('pre.agv > i,h2,p,li')].find(e => e.getBoundingClientRect().bottom > 32)
  return [e.textContent.slice(0, 10), document.caretRangeFromPoint(200, 34)?.startOffset] })()"""


def scrolled(p, y):
    """As by the user: what the page did itself is over by then."""
    p.tab.wait_for_timeout(250)
    p.js(f"scrollTo(0, {y})")
    p.settle()


def widths(p, *all, height=600):
    """The web view at each of these widths, as while an edge is dragged, and then as at first."""
    for width in (*all, 824):
        p.tab.set_viewport_size({"width": width, "height": height})
        p.settle()
        yield width


def stays(p, what, at, *all):
    """Something is still in view at each width, and where it was at the end."""
    top = f"document.querySelector({json.dumps(at)}).getBoundingClientRect().top"
    before = p.js(top)
    for width in widths(p, *all):
        same(f"{what} in view at {width}", p.js(f"{top} >= 30 && document.querySelector({json.dumps(at)}).getBoundingClientRect().bottom <= innerHeight"), True)
    assert abs(p.js(top) - before) <= 1, f"{what} went from {before} to {p.js(top)}"


@case
def wrapped_lines_keep_their_place_at_another_width(open):
    p = open("".join(f"{n:04} {WORDS}\n" for n in range(1, 301)), "try.txt", page=File)
    p.key("w")
    scrolled(p, 9020)
    line, letter = p.js(UPPER)
    assert letter > 60, "the view starts inside a line"
    for width in widths(p, 700, 520, 400, 1100):
        now = p.js(UPPER)
        # The letter is in the first row, which starts at most a row's length before it.
        assert now[0] == line and letter - 160 < now[1] <= letter, (width, now)
    same("back where it was", p.js("scrollY"), 9020)
    scrolled(p, 0)
    same("the top stays the top", [p.js("scrollY") for _ in widths(p, 520, 1100)], [0, 0, 0])
    scrolled(p, "1e6")
    end = p.js("scrollY")
    list(widths(p, 1100, 520))
    same("from the end, though a wide page ends sooner", p.js("scrollY"), end)


@case
def a_markdown_page_keeps_its_place_at_another_width(open):
    p = open("".join(f"## Part {n}\n\n{n}: {WORDS}\n\n- {WORDS}\n- two\n\n> {WORDS}\n\n" for n in range(100, 160)), "/try.md")
    for at, into in (("h2", 5), ("p", 25), ("li", 25), ("blockquote p", 25)):
        scrolled(p, f"scrollY + Math.round([...document.querySelectorAll('{at}')].findLast(e => e.textContent.trim() && !e.closest('div.agv') && e.compareDocumentPosition(document.querySelectorAll('h2')[30]) & 4).getBoundingClientRect().top) - 30 + {into}")
        (line, _), y = p.js(UPPER), p.js("scrollY")
        assert y > 2000, (at, y)
        same(f"the block that starts with {at}", [p.js(UPPER)[0] for _ in widths(p, 600, 420)], [line] * 3)
        same("back where it was", p.js("scrollY"), y)
    same("a heading", p.js("V.go('Part 140')").get("error"), None)
    p.settle()
    p.js("V.pin.id = 'pin'")
    stays(p, "the heading", "#pin", 600, 420)


@case
def what_was_asked_for_stays_in_view_at_another_width(open):
    p = open("".join(f"{n:04} {WORDS}\n" for n in range(1, 301)))
    p.key("/")
    p.type("0150")
    p.tab.wait_for_timeout(200)
    p.key("Enter")
    seen = "(() => { const b = V.hit(0).getBoundingClientRect(); return b.top >= 30 && b.bottom <= innerHeight })()"
    same("the match", [p.js(seen) for _ in widths(p, 600, 420, 360)], [True] * 4)
    # Once the user scrolls, it is what they read that stays.
    scrolled(p, p.js("scrollY") + 260)
    line = p.js(UPPER)[0]
    same("the first line", [p.js(UPPER)[0] for _ in widths(p, 600, 420)], [line] * 3)
    p.key("Escape")
    p.note(200, "why?")
    p.click("button[title^='Your notes']")
    p.click(".agv-row")
    stays(p, "the note", ".agv-item", 600, 420)


@case
def a_low_view_shows_what_was_asked_for(open):
    p = open("".join(f"{n:04} {WORDS}\n" for n in range(1, 301)))
    p.note(200, "why?")
    p.click("button[title^='Your notes']")
    p.click(".agv-row")
    for width in widths(p, 600, 420, height=240):
        p.spot(".agv-item")


def changed(p):
    """Goes to a change on a page of wrapped lines, then away from it."""
    p.key("]")
    p.js("document.querySelectorAll('i[data-on]')[0].id = 'here'")
    stays(p, "the change", "#here", 600, 420)
    scrolled(p, p.js("scrollY") + 333)
    number = "[...document.querySelectorAll('section:not([hidden]) i:not(.agv-cut)')].find(e => e.getBoundingClientRect().bottom > 32).dataset.l"
    line = p.js(number)
    same("the first line", [p.js(number) for _ in widths(p, 600, 420)], [line] * 3)


@case
def a_reviewed_diff_keeps_its_place_at_another_width(open):
    changed(diff(open, ("a.c " + WORDS, 90, [20, 40, 60])))


@case
def the_changes_of_a_file_keep_their_place_at_another_width(open):
    p = changes(open, "a.c " + WORDS, 90, [20, 40, 60])
    p.key("w")
    changed(p)


@case
def a_page_as_it_looks_keeps_its_place_at_another_width(open):
    p = drawn(open, "".join(f"<p id=p{n}>{n} {WORDS}</p>\n" for n in range(100, 200)))
    p.tab.mouse.move(400, 300)
    p.tab.mouse.wheel(0, 3010)
    p.settle()
    first = "[...f.querySelectorAll('p')].find(e => e.getBoundingClientRect().bottom > 2).id"
    line, y = inside(p, first), p.js("V.y()")
    assert y > 2000, y
    same("the first block", [inside(p, first) for _ in widths(p, 600, 420)], [line] * 3)
    same("back where it was", p.js("V.y()"), y)
    p.js("V.to(0)")
    p.settle()
    same("the top stays the top", [p.js("V.y()") for _ in widths(p, 600, 420)], [0, 0, 0])


@case
def an_element_gone_to_in_a_page_as_it_looks_stays_in_view_at_another_width(open):
    p = drawn(open, "".join(f"<p id=p{n}>{n} {WORDS}</p>\n" for n in range(100, 200)))
    p.tab.mouse.move(400, 300)
    p.tab.mouse.wheel(0, 3010)
    p.settle()
    p.key("j")
    y = p.js("V.y()")
    p.key(*"jjjjj")
    low = "(b => [b.top >= 0 && b.bottom <= f.defaultView.innerHeight, b.top > 300])(f.querySelector('[data-agterm-cur]').getBoundingClientRect())"
    same("in the lower half, without a scroll", (inside(p, low), p.js("V.y()")), ([True, True], y))
    for width in widths(p, 600, 420):
        assert inside(p, low)[0], f"out of view at {width}"


@case
def a_page_as_it_looks_keeps_its_place_under_a_heading_that_stays(open):
    p = drawn(open, "".join(f"<h2>Part {n}</h2><p id=p{n}>\n{n} {WORDS} end\n</p>\n" for n in range(100, 200)), head="<style>h2{position:sticky;top:0;margin:0;background:#fff}</style>")
    p.tab.mouse.move(400, 300)
    p.tab.mouse.wheel(0, 3000)
    p.settle()
    first = "[...f.querySelectorAll('p')].find(e => e.getBoundingClientRect().bottom > 40).id"
    # The last row of a paragraph, which ends left of the middle, is the first under the heading.
    p.tab.mouse.wheel(0, inside(p, "[...f.querySelectorAll('p')].find(e => e.getBoundingClientRect().bottom > 60).getBoundingClientRect().bottom - 48"))
    p.settle()
    line, y = inside(p, first), p.js("V.y()")
    same("the first block", [inside(p, first) for _ in widths(p, 600, 420)], [line] * 3)
    same("back where it was", p.js("V.y()"), y)
    # The heading that was gone to stays at the top, so it is the text under it that is kept.
    same("a heading", p.js("V.go('Part 150')").get("error"), None)
    p.settle()
    y = p.js("V.y()")
    same("its text", [inside(p, first) for _ in widths(p, 600, 420, 1100)], ["p150"] * 4)
    same("back at the heading", p.js("V.y()"), y)
    # One further down is no goal either: the first text stays, and no step moves the page from it.
    p.key(*"jjjj")
    low = "(e => [e.localName, e.getBoundingClientRect().top > 100])(f.querySelector('[data-agterm-cur]'))"
    same("a heading further down", inside(p, low), ["h2", True])
    line, y = inside(p, first), p.js("V.y()")
    same("the first text", [inside(p, first) for _ in widths(p, 700, 600, 500, 420, 500, 600, 700)], [line] * 8)
    same("back again", p.js("V.y()"), y)


@case
def a_page_narrower_than_the_view_opens_as_it_looks(open):
    # Beside its text WebKit finds the document itself.
    p = drawn(open, "".join(f"<p id=p{n}>{n} a b c</p>\n" for n in range(100, 200)), head="<style>html{display:table;width:10px}</style>")
    same("nothing is thrown", p.js("(() => { V.settle(); return V.held })()"), None)
    p.key("j")
    same("the keys", inside(p, "f.querySelector('[data-agterm-cur]')?.id"), "p100")


@case
def a_box_that_scrolls_over_a_page_keeps_its_place_and_not_that_of_the_page(open):
    body = "".join(f"<p id=p{n}>{n} {WORDS}</p>\n" for n in range(100, 200))
    p = drawn(open, body + "<div id=box style='position:fixed;top:0;left:20%;width:60%;height:300px;overflow:auto;background:#fff'>" + body.replace("id=p", "id=b") + "</div>")
    p.tab.mouse.move(400, 500)
    p.tab.mouse.wheel(0, 2000)
    p.settle()
    p.tab.mouse.move(400, 100)
    p.tab.mouse.wheel(0, 2010)
    p.settle()
    first = "[...f.querySelectorAll('#box p')].find(e => e.getBoundingClientRect().bottom > 2).id"
    line, y = inside(p, first), p.js("V.y()")
    assert y > 1000 and line != "b100", (y, line)
    same("the box, and the page behind it", [(inside(p, first), p.js("V.y()")) for _ in widths(p, 700, 600)], [(line, y)] * 3)


@case
def a_box_that_fits_when_wider_does_not_move_the_page_behind_it(open):
    p = drawn(open, "".join(f"<p style='width:400px'>{n} {WORDS}</p>\n" for n in range(100, 200)) + f"<div id=box style='position:fixed;top:0;left:20%;width:60%;height:320px;overflow:auto;background:#fff;font:14px sans-serif'>{WORDS * 6}</div>")
    p.tab.mouse.move(400, 500)
    p.tab.mouse.wheel(0, 2000)
    p.settle()
    p.tab.mouse.move(400, 60)
    p.tab.mouse.wheel(0, 40)
    p.settle()
    y, inner = p.js("V.y()"), "f.getElementById('box').scrollTop"
    assert inside(p, inner) > 0, inside(p, inner)
    seen = [(inside(p, inner) > 0, p.js("V.y()")) for _ in widths(p, 1400, 1450, 1500)]
    same("it fits, and the page is where it was", seen[:3], [(False, y)] * 3)
    same("back again", seen[3][1], y)


@case
def a_page_as_it_looks_keeps_its_place_at_a_picture(open):
    p = drawn(open, "".join(f"<p id=p{n}>{n} {WORDS}</p>\n<p id=c{n}><img width=100 height=200 src='data:image/gif;base64,R0lGODlhAQABAAAAACwAAAAAAQABAAA='>\n</p>\n" for n in range(100, 160)))
    p.tab.mouse.move(400, 300)
    p.tab.mouse.wheel(0, 3010)
    p.settle()
    p.tab.mouse.wheel(0, inside(p, "[...f.querySelectorAll('img')].find(e => e.getBoundingClientRect().top > 0).getBoundingClientRect().top + 90"))
    p.settle()
    first = "[...f.querySelectorAll('p')].find(e => e.getBoundingClientRect().bottom > 2).id"
    line, y = inside(p, first), p.js("V.y()")
    same("a picture", line[0], "c")
    same("the first block", [inside(p, first) for _ in widths(p, 600, 420)], [line] * 3)
    same("back where it was", p.js("V.y()"), y)


@case
def a_list_in_a_list_keeps_its_place_at_another_width(open):
    p = open("".join(f"## Part {n}\n\n- {n} {WORDS * 4}\n  - {n} inner {WORDS}\n\n" for n in range(100, 160)), "/try.md")
    scrolled(p, "scrollY + Math.round([...document.querySelectorAll('li')].filter(e => e.querySelector('ul'))[30].getBoundingClientRect().top) - 30 + 30")
    (line, letter), y = p.js(UPPER), p.js("scrollY")
    for width in widths(p, 600, 360):
        now = p.js(UPPER)
        assert now[0] == line and letter - 130 < now[1] <= letter + 1, (width, now, letter)
    same("back where it was", p.js("scrollY"), y)


@case
def a_note_higher_than_the_view_keeps_the_end_that_shows(open):
    p = open("".join(f"{n:04} {WORDS}\n" for n in range(1, 301)))
    p.click("pre.agv > i:nth-of-type(8)")
    p.tab.locator(".agv-editor textarea").evaluate("a => { a.value = 'row\\n'.repeat(80); a.dispatchEvent(new Event('input', { bubbles: true })) }")
    p.settle()
    end = "(b => b.height > innerHeight && b.bottom > 100 && b.bottom <= innerHeight)(document.querySelector('.agv-editor textarea').getBoundingClientRect())"
    same("the end of the text is in view", [p.js(end)] + [p.js(end) for _ in widths(p, 600, 700)], [True] * 4)


@case
def a_log_at_its_top_stays_there_at_another_width(open):
    p = open("".join(f"{n:04} {WORDS}\n" for n in range(1, 301)), "try.log", page=File, follow=True)
    p.key("w")
    p.key("/")
    p.type("0003")
    p.tab.wait_for_timeout(200)
    p.key("Enter")
    p.key("Escape")
    p.key("g")
    same("the top", [p.js("scrollY") for _ in widths(p, 520, 400)], [0, 0, 0])


@case
def a_table_and_records_laid_out_keep_their_place_at_another_width(open):
    # The names of the columns are too high to stay in view in a narrow page.
    table = "".join(f"{n:04},{'x' * (n % 50)},{WORDS}\n" for n in range(1, 301))
    for name, body in (("/try.csv", f"number,{WORDS * 3},remark\n" + table), ("/try.jsonl", "".join(json.dumps({"n": n, "of": [n, WORDS]}) + "\n" for n in range(1, 301)))):
        p = open(body, name)
        if name.endswith("l"):
            p.key("e")
        scrolled(p, 9020)
        row = ROWS + ".findIndex(e => !(e === V.head && V.stuck()) && e.getBoundingClientRect().bottom > V.top() + 2) + 1"
        first, y = p.js(row), p.js("scrollY")
        assert first > 20, first
        same("the first row, " + name, [p.js(row) for _ in widths(p, 600, 420)], [first] * 3)
        same("back where it was", p.js("scrollY"), y)
        p.note(200, "why?")
        p.key("n")
        stays(p, "the note", ".agv-item", 600, 420)
        p.close()


@case
def a_followed_log_stays_at_its_end_at_another_width(open):
    p = open("".join(f"{n:04} {WORDS}\n" for n in range(1, 301)), "try.log", page=File, follow=True)
    p.key("w")
    left = "document.documentElement.scrollHeight - innerHeight - scrollY"
    for width in widths(p, 600, 420, 1100):
        assert p.js(left) <= 1 and p.js("V.follow"), (width, p.js(left), p.js("V.follow"))
    scrolled(p, 9020)
    same("it pauses", p.js("V.follow"), False)
    line = p.js(UPPER)[0]
    same("the first line", [(p.js(UPPER)[0], p.js("V.follow")) for _ in widths(p, 600, 420)], [(line, False)] * 3)


@case
def d_goes_back_to_the_file(open):
    p = changes(open, "a.c", 40, [20])
    p.key("Shift+D", "Meta+d", "Control+d")
    same("other keys", p.switched, 0)
    p.key("d")
    same("the switch", p.switched, 1)
    p.key("/")
    p.type("add")
    same("typed in Find", (p.switched, p.js("V.field.value")), (1, "add"))


@case
def d_goes_from_a_file_to_its_changes(open):
    p = open("# One\n\ntwo\n", "a.md", page=File, files=True)
    p.key("d")
    same("the switch", p.switched, 1)
    # Caps Lock, and layouts without Latin letters, where the place of the key counts.
    for key, code, more, n in [("D", "KeyD", "", 2), ("в", "KeyD", "", 3), ("δ", "KeyD", "", 4), ("D", "KeyD", ",shiftKey:true", 4), ("В", "KeyD", ",shiftKey:true", 4),
                               ("а", "KeyF", "", 4), ("e", "KeyD", "", 4), ("d", "KeyD", ",repeat:true", 4), ("d", "KeyD", ",metaKey:true", 4)]:
        p.js(f"void document.body.dispatchEvent(new KeyboardEvent('keydown',{{bubbles:true,key:'{key}',code:'{code}'{more}}}))")
        p.settle()
        same(f"{key} {code} {more}", p.switched, n)


@case
def changes_read_again_stay_in_place(open):
    p = changes(open, "a.c", 200, [10, 90, 150])
    p.key("]")
    p.tab.wait_for_timeout(250)
    p.js("scrollTo(0, 700)")
    p.settle()
    p.start()
    same("in the middle", (p.js("scrollY"), p.js(CHANGE)), (700, ["a.c 90 old", "a.c 90 new"]))
    p.key("[")
    same("a step from there", p.js(CHANGE)[0], "a.c 10 old")
    p.tab.wait_for_timeout(250)
    p.js("scrollTo(0, 0)")
    p.settle()
    p.start()
    same("at the top", p.js("scrollY"), 0)


FILES = {"a.txt": "a one\na two\na three\n", "b.md": "# B\n\nb text\n", "sub/c.txt": "".join(f"c {n}\n" for n in range(1, 101)), "z.bin": b"\0"}
MARKED = "document.querySelector('.agv-cur.agv-item')?.dataset.key"


@case
def a_review_of_a_folder_goes_from_file_to_file(open):
    cards = [{"kind": "question", "text": "Why two?", "path": "a.txt", "lines": "2", "options": [{"label": "Yes"}, {"label": "No"}]},
             {"kind": "question", "text": "Why ninety?", "path": "sub/c.txt", "lines": "90"}, {"kind": "remark", "text": "All of b", "path": "b.md", "lines": None}]
    p = open(FILES, page=Folder, cards=cards)
    same("the file of the first card", (p.file(), p.js(MARKED), p.text(".agv-card .agv-text")), ("a one", "A1", ["Why two?"]))
    wrapped = "document.body.classList.contains('wrap')"
    same("its lines wrap from the start", p.js(wrapped), True)
    p.later(1000)  # no key counts in the first half second
    # The tree has folders where their names put them.
    p.key("u")
    same("the next question is in another file", (p.file(), p.js(MARKED), p.js(wrapped)), ("c 1", "A2", True))
    p.spot(".agv-cur")
    p.key("u")
    same("and around", (p.file(), p.js(MARKED)), ("a one", "A1"))
    p.key("w")
    p.click(line(3))
    p.type("three")
    p.key("Meta+Enter")
    p.goes_to("b.md")
    same("the markdown", (p.file(), p.text(".agv-card .agv-text")), ("B", ["All of b"]))
    p.key("A")
    p.type("the whole")
    p.key("Meta+Enter")
    same("the notes", p.notes(), [("a.txt", 3, "three"), ("b.md", 0, "the whole")])
    p.key("n")
    same("the next note", (p.file(), p.js(MARKED), p.js(wrapped)), ("a one", "3:a.txt", False))
    p.key("p")
    same("and back", p.file(), "B")
    p.click("button[title^='Your notes']")
    same("the list", p.text(".agv-row"), ["3\na.txt three", "file\nb.md the whole"])
    p.click(".agv-row:nth-child(1)")
    same("a pick goes to the note there", (p.file(), p.js(MARKED), p.editor()), ("a one", "3:a.txt", None))
    p.click("button[title^='Questions']")
    same("the questions", [t.split("\n")[1] for t in p.text(".agv-row")], ["a.txt Why two?", "sub/c.txt Why ninety?", "b.md All of b"])
    p.key("Escape")
    p.key("q", "q")
    same("a submit goes to what is open", (p.file(), p.js(MARKED)), ("a one", "A1"))


@case
def a_file_with_a_note_stays_as_it_was(open):
    p = open(FILES, page=Folder)
    p.goes_to("a.txt")
    p.click(line(2))
    p.type("half")
    p.write("a.txt", "new\n")
    p.later(5000)
    same("while it is written", (p.file(), p.editor()), ("a one", ["half", True]))
    p.key("Meta+Enter")
    p.later(5000)
    same("saved", (p.file(), p.notes()), ("a one", [("a.txt", 2, "half")]))
    os.remove(os.path.join(p.folder, "a.txt"))
    p.later(5000)
    same("gone", (p.file(), p.text(".agv-mine")), ("a one", ["half"]))
    # One without a note follows the disk.
    p.goes_to("b.md")
    p.write("b.md", "# Other\n")
    p.later(5000)
    same("the new text", p.file(), "Other")
    p.key("n")
    same("the copy of what is gone", (p.file(), p.js(MARKED)), ("a one", "2:a.txt"))


@case
def going_to_another_file_keeps_the_open_note(open):
    p = open(FILES, page=Folder)
    p.goes_to("a.txt")
    p.click(line(1))
    p.type("typed")
    p.goes_to("sub/c.txt")
    same("saved on the way", (p.file(), p.notes()), ("c 1", [("a.txt", 1, "typed")]))
    p.click(line(5))
    p.tab.locator(".agv-editor textarea").evaluate("a => a.setRangeText('é'.repeat(33000))")
    p.type("!")
    said = p.goes_to("b.md")
    same("a refused text stays", (said["ok"], p.file(), len(p.editor()[0])), (False, "c 1", 33001))
    p.key("Escape")
    p.goes_to("b.md")
    same("then it goes", p.file(), "B")


@case
def a_file_without_lines_takes_one_note(open):
    p = open(FILES, page=Folder)
    p.goes_to("z.bin")
    same("what the page says", p.file(), "Not a text file")
    p.key("a")
    same("there is no line", p.editor(), None)
    p.key("A")
    p.type("why is it here, d?")
    same("a letter of the page is typed", p.switched, 0)
    p.key("Meta+Enter")
    same("the note", (p.notes(), p.text(".agv-mine")), ([("z.bin", 0, "why is it here, d?")], ["why is it here, d?"]))


@case
def names_of_files_are_text_in_a_review_of_a_folder(open):
    odd = "a\n<img src=x onerror=alert(1)>\u202etxt.b"
    p = open({odd: "odd\n", "z.txt": "z\n"}, page=Folder)
    p.goes_to(odd)
    p.click(line(1))
    p.type("note")
    p.key("Meta+Enter")
    p.goes_to("z.txt")
    p.click("button[title^='Your notes']")
    same("the row", p.text(".agv-row"), ["1\na <img src=x onerror=alert(1)>\\u{202e}txt.b note"])
    same("no element of it", p.js("document.querySelectorAll('.agv-row img').length"), 0)
    p.click(".agv-row")
    same("the file", (p.file(), p.notes()), ("odd", [(odd, 1, "note")]))


@case
def letters_of_the_tree_work_in_the_file(open):
    p = open(FILES, page=Folder)
    p.goes_to("a.txt")
    p.js("R.key('j')")
    p.settle()
    p.js("R.key('A')")
    p.settle()
    p.type("from the tree")
    same("a note on the file", p.editor(), ["from the tree", True])
    p.js("R.key('Enter', true)")
    p.settle()
    same("Command-Return there saves it", p.notes(), [("a.txt", 0, "from the tree")])


@case
def changes_in_a_review_of_a_folder_take_no_note(open):
    p = open(FILES, page=Folder, git=True)
    p.write("a.txt", "a one\na 2\na three\n")
    p.later(5000)
    p.goes_to("a.txt")
    p.click(line(1))
    p.type("mine")
    p.key("Meta+Enter")
    p.later(5000)
    said = p.ask("session.overlay.diff", {"mode": "on"})
    same("the changes", (said["ok"], said.get("error")), (True, None))
    p.later(5000)
    same("what shows", (p.text(".agv-file .d"), p.text(".agv-file .a")), (["a two"], ["a 2"]))
    p.click(".agv-file .a")
    p.key("a")
    same("no note opens there", (p.editor(), p.notes()), (None, [("a.txt", 1, "mine")]))
    p.key("n")
    same("the way to a note leads to the text", (p.file(), p.js(MARKED)), ("a one", "1:a.txt"))


def run(cases, app, browser):
    ran = 0
    for work in cases:
        pages = []
        signal.alarm(LIMIT)

        def open(*args, page=Review, **more):
            pages.append(page(app, browser, *args, **more))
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
