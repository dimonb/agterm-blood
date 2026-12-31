#!/usr/bin/env python3
"""Calls methods of a page in a hidden app on macOS, gives pages another tint, inserts text into a note, and reviews a page that tries to get out: python3 tools/try-calls.py build/agterm-blood build/agbloodctl

The tests of Blood have no web view, so what runs in the page is tried here. The app has a home, settings, state and socket of its own
in a temporary folder and is stopped by its own process, so a running app is not touched. Every wait has a limit.
"""
import json
import os
import re
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import traceback

PAGE = """<!doctype html><title>Loading</title><script type="module">
const said = [], note = (name, work) => work().then(() => said.push(name + ': taken'), e => said.push(name + ': ' + String(e.message ?? e)))
const open = []
const remove = await agterm.expose('t', {
  echo: p => p, nothing() {}, async later({v}) { await new Promise(r => setTimeout(r, 50)); return v }, self() { return this === undefined ? 0 : typeof this.echo },
  bad() { throw new Error('no such note') }, line() { throw 'a\\nb\\u009b2J' }, hard() { throw {toString() { throw 1 }} }, long() { throw new Error('e'.repeat(5000)) },
  fn: () => () => 1, big: () => 1n, nan: () => NaN, date: () => new Date(), loop() { const a = {}; a.a = a; return a }, odd: () => ({a: undefined, b: [undefined]}),
  size: ({n}) => 'x'.repeat(n), deep({n}) { let v = 0; for (let i = 0; i < n; i++) v = [v]; return v }, wide: ({n}) => 'é'.repeat(n),
  lone: () => '\\ud800', held: () => new Promise(r => open.push(r)), holds: () => open.length, cut() { document.title = 'Half \\ud83d' },
  said: () => said, leave() { setTimeout(() => location.reload(), 0); return new Promise(() => {}) },
  gone: () => remove(), again: () => agterm.expose('t', {echo: () => 'other'}), more: ({n}) => agterm.expose('m' + n, Object.fromEntries(Array.from({length: n}, (_, i) => ['a' + i, () => i]))).then(() => n),
  call: ({to}) => agterm.request('session.overlay.call', {target: to, args: {method: 't.echo'}}).then(r => r, e => String(e.message ?? e)),
  ask: ({cmd, args}) => agterm.request(cmd, {args}).then(r => r, e => String(e.message ?? e)),
  spoil({text}) { const real = JSON.stringify; JSON.stringify = () => text; setTimeout(() => JSON.stringify = real, 0); return 1 },
  half() { throw new Error('a'.repeat(999) + '\\u{1f600} more') }, broken() { throw 'x\\ud800y' },
  mark({v}) { window.marked = v; return true }, marked: () => window.marked, go({to}) { setTimeout(() => location.href = to, 0); return true },
})
await note('twice', () => agterm.expose('t', {echo() {}}))
await note('name', () => agterm.expose('a b', {c() {}}))
await note('dot', () => agterm.expose('a', {'b.c'() {}}))
await note('empty', () => agterm.expose('a', {}))
await note('no function', () => agterm.expose('a', {b: 1}))
const post = body => webkit.messageHandlers.agtermCalls.postMessage(body)
await note('post twice', () => post({token: 'x', names: ['t.echo']}))
await note('post name', () => post({token: 'x', names: ['a\\u202e.b']}))
await note('post shape', () => post({token: 7, names: 'a.b'}))
await note('post half', () => post({token: 'x', names: ['a\\ud800.b']}))
await note('post long', () => post({token: 'x', names: ['a.' + 'b'.repeat(400)]}))
await note('frame', () => new Promise((_, refused) => {
  addEventListener('message', e => refused(e.data))
  const frame = document.createElement('iframe')
  frame.srcdoc = `<script>(async () => webkit.messageHandlers.agtermCalls.postMessage({token: 'f', names: ['f.a']}))().then(() => 'let in', e => String(e.message ?? e)).then(t => parent.postMessage(t, '*'))<\\/script>`
  document.body.append(frame)
}))
await note('frozen', async () => { 'use strict'; agterm.expose = 1 })
document.title = 'Ready'
</script>"""

NO_PAGE = "550e8400-e29b-41d4-a716-446655440000"


class App:
    def __init__(self, exe, ctl, home):
        self.ctl, self.home = ctl, home
        os.makedirs(home + "/state", 0o700)
        open(home + "/config.toml", "w").close()
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(("AGTERM_", "BLOOD_", "XDG_"))}
        self.env.update(HOME=home, SHELL="/bin/sh")
        env = dict(self.env, AGTERM_BLOOD_STATE_DIR=home + "/state", AGTERM_BLOOD_HIDDEN="1", AGTERM_BLOOD_HOLD="0")
        self.log = open(home + "/log", "w+")
        self.process = subprocess.Popen([exe, "--config", home + "/config.toml"], env=env, cwd=home, stdin=subprocess.DEVNULL, stdout=self.log, stderr=self.log)

    def run(self, *args):
        done = subprocess.run([self.ctl, *args, "--socket", self.home + "/state/agterm.sock"], env=self.env, cwd=self.home, capture_output=True, text=True, timeout=60)
        return done.returncode, done.stdout, done.stderr

    def ask(self, *args):
        code, out, err = self.run(*args)
        assert code == 0, f"{args}: {out}{err}"
        return json.loads(out)["result"]

    def call(self, page, method, **params):
        code, out, err = self.run("call", f"{page}:{method}", "--args", json.dumps(params))
        assert out.count("\n") == 1, f"{method}: {out!r} {err!r}"
        answer = json.loads(out)
        assert code == (0 if answer["ok"] else 1)
        return answer["result"]["value"] if answer["ok"] else (answer["code"], answer["error"])

    def pages(self):
        return {p["id"]: p for w in self.ask("tree", "--json")["tree"]["workspaces"] for s in w["sessions"] for p in s.get("htmlOverlays", [])}

    def session(self, page):
        return next(s["id"] for w in self.ask("tree", "--json")["tree"]["workspaces"] for s in w["sessions"] if any(p["id"] == page for p in s.get("htmlOverlays", [])))

    def open(self, name, *flags):
        page = self.ask("session", "overlay", "open", "--page", "--html", f"{self.home}/{name}", *flags, "--json")["pageID"]
        self.until(name, lambda: self.pages()[page]["state"] == "loaded")
        return page

    def until(self, what, check):
        end, why = time.monotonic() + 30, ""
        while time.monotonic() < end:
            assert self.process.poll() is None, f"the app ended with {self.process.returncode} before: {what}"
            try:
                if check():
                    return
            except (AssertionError, KeyError) as e:  # not there yet
                why = e
            time.sleep(0.1)
        raise AssertionError(f"not within 30 s: {what} {why}")


def same(what, got, want):
    assert got == want, f"{what}: {got!r}, not {want!r}"


def try_all(app):
    app.until("an answer", lambda: app.ask("tree", "--json"))
    for name in ("a.html", "b.html", "plain.html"):
        with open(f"{app.home}/{name}", "w") as f:
            f.write(PAGE if name != "plain.html" else "<title>Plain</title>")
    with open(app.home + "/note.txt", "w") as f:
        f.write("one\n")
    page, other = app.open("a.html", "--js", "--cwd", app.home), app.open("b.html", "--js")  # without --cwd a page cannot load itself again
    for p in (page, other):
        app.until("its methods", lambda: app.pages()[p].get("title") == "Ready")
    call = lambda method, **params: app.call(page, "t." + method, **params)

    # An app at rest answers as fast as the page does.
    time.sleep(2)
    start = time.monotonic()
    for _ in range(10):
        app.pages()
    middle = time.monotonic()
    for i in range(10):
        same("echo", call("echo", v=i), {"v": i})
    asks, calls = middle - start, time.monotonic() - middle
    assert calls < 2 * asks + 2, f"10 calls took {calls} s, 10 other requests {asks} s"

    names = app.pages()[page]["methods"]
    assert names == sorted(names) and "t.echo" in names and all(n.startswith("t.") for n in names), names
    odd = {"a": [1.5, None, {"é": "\u2028\x7f\x9b\n"}], "window": "w"}
    same("echo", call("echo", **odd), odd)
    code, out, _ = app.run("call", f"{page}:t.echo", "--args", json.dumps(odd))
    assert code == 0 and not any(0x7F <= ord(c) < 0xA0 for c in out), out
    for method, params, want in [
        ("nothing", {}, None), ("later", {"v": False}, False), ("self", {}, "function"), ("odd", {}, {"b": [None]}),
        ("bad", {}, ("failed", "no such note")), ("line", {}, ("failed", "a\nb\x9b2J")), ("hard", {}, ("failed", "the handler failed")), ("long", {}, ("failed", "e" * 1000)),
        ("half", {}, ("failed", "a" * 999 + "\ufffd")), ("broken", {}, ("failed", "x\ufffdy")),
        ("fn", {}, ("failed", "the answer holds a value that is not JSON")), ("big", {}, ("failed", "the answer holds a value that is not JSON")),
        ("nan", {}, ("failed", "the answer holds a value that is not JSON")), ("date", {}, ("failed", "the answer holds a value that is not JSON")),
        ("loop", {}, ("failed", "the answer refers to itself")), ("size", {"n": 1048576}, ("too_large", "the answer is larger than 1048576 bytes")),
        ("wide", {"n": 600000}, ("too_large", "the answer is larger than 1048576 bytes")), ("size", {"n": 1048574}, ("too_large", "the reply is larger than 1048576 bytes")),
        ("deep", {"n": 127}, ("failed", "t.deep answered a value that is not JSON")), ("lone", {}, ("failed", "t.lone answered a value that is not JSON")),
        ("none", {}, ("no_method", "the page has no method t.none")), ("again", {}, ("failed", "expose: t.echo is already registered")),
    ]:
        same(method, call(method, **params), want)
    same("a large answer", len(call("size", n=1000000)), 1000000)
    deep = call("deep", n=126)
    for _ in range(126):
        deep = deep[0]
    same("a deep answer", deep, 0)
    said = dict(line.split(": ", 1) for line in call("said"))
    for name in said:
        assert said[name] != "taken", (name, said)
    same("what a page is told", (said["twice"], said["post twice"], said["post name"], said["post shape"], said["post half"]),
         ("expose: t.echo is already registered", "expose: a method is already registered", "invalid registration", "invalid registration", "invalid registration"))
    assert "at most" in said["post long"], said
    same("what a frame is told", said["frame"], "requests from frames are refused")
    assert not any(n.startswith("f.") for n in app.pages()[page]["methods"])
    for to in (page, other):
        assert "not available to a page" in json.dumps(call("call", to=to)), "a page called a page"
    review = app.ask("review", "open", f"{app.home}/note.txt", "--target", app.ask("session", "new", "--json")["id"], "--json")["id"]
    shown = next(p for p in app.pages().values() if p.get("review") == review)
    same("the page of a review", app.call(shown["id"], "t.echo"), ("no_service", "no page with that id takes calls"))
    for cmd in ("open", "show", "note", "answer", "submit", "cancel", "result"):
        assert "not available to a page" in json.dumps(call("ask", cmd=f"review.{cmd}", args={"review": {"id": review}})), f"a page ran review.{cmd}"
    app.ask("review", "cancel", review, "--json")
    call("cut")
    app.until("a title with half a letter", lambda: app.pages()[page]["title"] == "Half \ufffd")
    same("more than there is room for", call("more", n=257)[0], "failed")

    plain, code = app.open("plain.html", "--js"), app.open("plain.html")
    panel = app.ask("sidebar", "panel", "open", "--html", f"{app.home}/b.html", "--js", "--json")["pageID"]
    same("a page of the sidebar", app.call(panel, "t.echo"), ("no_service", "no page with that id takes calls"))
    same("no methods", app.call(plain, "t.echo"), ("no_method", "the page has no method t.echo"))
    for p in (code, NO_PAGE):
        same("no page", app.call(p, "t.echo"), ("no_service", "no page with that id takes calls"))

    # 64 wait for one page, the app answers others meanwhile, and all get their answer.
    held = []

    def hold():
        answer = call("held")
        while answer[0] == "busy":  # an `echo` below had its place
            answer = call("held")
        held.append(answer)

    threads = [threading.Thread(target=hold, daemon=True) for _ in range(64)]
    for t in threads:
        t.start()
    app.until("a full page", lambda: call("echo") == ("busy", "the page has 64 calls waiting"))
    same("the other page", app.call(other, "t.echo", v=1), {"v": 1})
    asked = time.monotonic()
    app.pages()
    assert time.monotonic() - asked < 5, "the app does not answer while calls wait"
    app.run("session", "overlay", "reload", "--target", app.session(page))
    for t in threads:
        t.join(40)
    same("the calls of a page that loads again", held, [("gone", "the page closed or loaded another document")] * 64)
    app.until("its methods again", lambda: call("echo", v=2) == {"v": 2})

    # The other page is full until all 64 have waited for 30 seconds, so the rest is tried meanwhile.
    slow = []

    def wait():
        start = time.monotonic()
        slow.append((app.call(other, "t.held"), time.monotonic() - start))

    waits = [threading.Thread(target=wait, daemon=True) for _ in range(64)]
    for t in waits:
        t.start()

    call("mark", v=7)
    call("go", to="plain.html")
    app.until("the next document", lambda: app.pages()[page].get("title") == "Plain")
    same("the next document", call("echo"), ("no_method", "the page has no method t.echo"))
    app.ask("session", "overlay", "navigate", "back", "--target", app.session(page), "--json")
    app.until("the methods of the one before", lambda: call("echo", v=4) == {"v": 4})
    same("it was not loaded again", call("marked"), 7)
    same("a page that leaves", call("leave"), ("gone", "the page closed or loaded another document"))
    app.until("its methods again", lambda: call("echo", v=3) == {"v": 3})
    # The scripts of the page can undo what this app's script stands on.
    for text in ('1}\n{"ok":true', '"a\nb"', '"\0a\0\n""\0', '"\0a\0\x1b""\0', "[1,]", "-NaN"):  # the third and fourth are read as UTF-16
        same(f"no JSON {text!r}", call("spoil", text=text), ("failed", "t.spoil answered a value that is not JSON"))

    ends = []
    last = threading.Thread(target=lambda: ends.append(call("held")), daemon=True)
    session, holds = app.session(page), call("holds")
    last.start()
    app.until("the call to reach the page", lambda: call("holds") > holds)
    app.ask("session", "close", "--target", session, "--json")
    last.join(20)
    same("a call of a page that closes", ends, [("gone", "the page closed or loaded another document")])
    same("a closed page", call("echo"), ("no_service", "no page with that id takes calls"))

    for t in waits:
        t.join(60)
    same("calls without an answer", {answer for answer, _ in slow}, {("timeout", "no answer in time; the handler may still have done its work")})
    assert len(slow) == 64 and all(29 < s < 45 for _, s in slow), slow
    same("the page after it", app.call(other, "t.echo", v=1), {"v": 1})
    app.call(other, "t.gone")
    same("what it took back", app.call(other, "t.echo"), ("no_method", "the page has no method t.echo"))


# What a reviewed HTML page tries to reach, when it is shown in the web view of macOS, which takes some of this in other ways than
# the WebKit of tools/try-pages.py. All of it is green, so a picture of it says whether it was drawn.
AWAY = """<!doctype html><html><head><meta http-equiv=refresh content='0;url=AT/refresh'><base href=AT/ target=_top></head><body style="background:#0f0;color:#0f0">
<script>fetch('AT/script')</script><img src=AT/picture onerror="fetch('AT/handler')"><link rel=stylesheet href=AT/sheet><style>@import url(AT/import);p{background:url(AT/css)}</style><p>text</p>
<link rel=preload as=image href=AT/preload><link rel=prefetch href=AT/prefetch><link rel=preconnect href=AT><iframe src=AT/frame></iframe><iframe srcdoc="<img src=AT/inner>"></iframe>
<object data=AT/object></object><embed src=AT/embed><video autoplay src=AT/video></video><form action=AT/form><input autofocus></form></body></html>"""


def dots(path):
    """Dots all over a picture, as blue, green and red."""
    subprocess.run(["sips", "-s", "format", "bmp", path, "--out", path + ".bmp"], check=True, capture_output=True)
    with open(path + ".bmp", "rb") as f:
        data = f.read()
    start, wide, high, bits = struct.unpack_from("<I", data, 10)[0], *struct.unpack_from("<ii", data, 18), struct.unpack_from("<H", data, 28)[0] // 8
    row = (wide * bits + 3) // 4 * 4
    return [tuple(data[start + y * row + x * bits :][:3]) for x in range(0, wide, 16) for y in range(0, abs(high), 16)]


def picture(app, page):
    """The dots of a page as it is drawn."""
    with socket.socket(socket.AF_UNIX) as wire:
        wire.connect(app.home + "/state/agterm.sock")
        wire.sendall(json.dumps({"cmd": "window.screenshot", "args": {"path": app.home + "/page.png", "page": page}}).encode() + b"\n")
        assert json.loads(wire.makefile().readline())["ok"], "no picture"
    return dots(app.home + "/page.png")


def try_review(app):
    """A page under review is drawn, and asks for nothing."""
    app.until("an answer", lambda: app.ask("tree", "--json"))
    calls = {"review": [], "page": []}

    def hear(listener, said):
        while True:
            wire = listener.accept()[0]
            wire.settimeout(1)
            try:
                said.append(re.sub(rb"^\w+ (\S+)[^\0]*", rb"\1", wire.recv(4096)).decode())
            except OSError:
                said.append("only a connection")
            wire.close()

    for name, said in calls.items():
        listener = socket.create_server(("127.0.0.1", 0))
        threading.Thread(target=hear, args=(listener, said), daemon=True).start()
        with open(f"{app.home}/{name}.html", "w") as f:
            f.write(AWAY.replace("AT", f"http://127.0.0.1:{listener.getsockname()[1]}"))
    review = app.ask("review", "open", f"{app.home}/review.html", "--render", "--json")["id"]
    page = next(i for i, p in app.pages().items() if p.get("review") == review)
    app.until("the reviewed page", lambda: app.pages()[page]["state"] == "loaded")
    time.sleep(2)

    def look(when):
        seen = picture(app, page)
        drawn = 100 * sum(b < 90 and g > 200 and r < 140 for b, g, r in seen) // len(seen)
        assert drawn > 50, f"the page is not drawn {when}: {drawn} % of it"

    look("at first")
    # The frame loads once for each load of the page around it.
    app.ask("session", "overlay", "reload", "--target", app.session(page), "--json")
    time.sleep(2)
    app.until("the page again", lambda: app.pages()[page]["state"] == "loaded")
    look("after a reload")
    same("what the reviewed page asked for", calls["review"], [])
    app.ask("review", "cancel", review, "--json")
    # The same page without a review, so that the silence says something.
    app.open("page.html", "--js")
    app.until("a common page to ask", lambda: {"/script", "/picture", "/sheet", "/frame"} <= set(calls["page"]))


DRESS = """<!doctype html><title>Loading</title><script type="module">
await agterm.expose('d', {side: () => getComputedStyle(document.documentElement).getPropertyValue('--agterm-sidebar-background'), ground: () => getComputedStyle(document.documentElement).backgroundColor,
  sheets: () => document.querySelectorAll('style').length,
  mark() { window.marked = 1; return true }, marked: () => window.marked ?? 0})
document.title = 'Ready'
</script>"""


def try_dress(app):
    """A new tint of the sidebar is in an open page at its next load, and in a review at once."""
    app.until("an answer", lambda: app.ask("tree", "--json"))
    with open(app.home + "/dress.html", "w") as f:
        f.write(DRESS)
    with open(app.home + "/side.html", "w") as f:
        f.write("<body style='background:var(--agterm-sidebar-background)'>")
    page = app.open("dress.html", "--js", "--cwd", app.home)
    app.until("its methods", lambda: app.pages()[page].get("title") == "Ready")
    review = app.ask("review", "open", app.home + "/side.html", "--render", "--json")["id"]
    shown = next(i for i, p in app.pages().items() if p.get("review") == review)
    app.until("the review", lambda: app.pages()[shown]["state"] == "loaded")
    call = lambda method: app.call(page, "d." + method)
    seen, drawn = [call("side")], []

    def paints():
        """The color that most of the review has. The screen's profile moves it a little, so it is only compared with others."""
        all = picture(app, shown)
        return max(set(all), key=all.count)

    time.sleep(1)
    drawn.append(paints())
    assert re.fullmatch("#[0-9a-f]{6}", seen[0]), seen
    for tint in (9, 1):
        with open(app.home + "/config.toml", "w") as f:
            f.write(f"sidebar_tint = {tint}\n")
        call("mark")
        app.ask("config", "reload", "--json")
        app.until("the review to have the tint", lambda: paints() != drawn[-1])
        drawn.append(paints())
        same("the page meanwhile", (call("side"), call("marked")), (seen[-1], 1))
        app.run("session", "overlay", "reload", "--target", app.session(page))
        app.until("the page again", lambda: call("marked") == 0)
        seen.append(call("side"))
        same("one look at a time", call("sheets"), 1)
    same("the colors", len(set(seen)), 3)
    for told, (b, g, r) in zip(seen, drawn):
        near = [sum(abs(x - y) for x, y in zip(bytes.fromhex(c[1:]), (r, g, b))) for c in seen]
        same(f"what the review drew for {told}, of {seen}: {drawn}", seen[near.index(min(near))], told)

    # Another theme does the same.
    dark = lambda color: sum(color) < 384
    ground = lambda: dark([int(n) for n in re.findall(r"\d+", call("ground"))])
    same("dark at first", (dark(drawn[-1]), ground()), (True, True))
    for name, want in (("Blood Light", False), ("Blood Dark", True)):
        with open(app.home + "/config.toml", "w") as f:
            f.write(f'theme = "{name}"\n')
        call("mark")
        app.ask("config", "reload", "--json")
        app.until(f"the review in {name}", lambda: dark(paints()) == want)
        same("the page meanwhile", (ground(), call("marked")), (not want, 1))
        app.run("session", "overlay", "reload", "--target", app.session(page))
        app.until("the page again", lambda: call("marked") == 0)
        same(f"the page in {name}", ground(), want)
    app.ask("review", "cancel", review, "--json")
    app.ask("session", "close", "--target", app.session(page), "--json")


def try_insert(app):
    """`insert --submit` saves the note of a review, which stays open, picks a row in the filter of a list, and presses Return elsewhere."""
    window = app.ask("window", "list", "--json")["windows"][0]["id"]
    with open(app.home + "/field.html", "w") as f:
        f.write("""<!doctype html><title>Loading</title><textarea autofocus></textarea><script type="module">
const said = []; addEventListener('keydown', e => said.push([e.key, e.metaKey, e.ctrlKey]))
await agterm.expose('d', {said: () => [said, document.querySelector('textarea').value]})
document.title = 'Ready'
</script>""")
    field = app.open("field.html", "--js", "--follow")
    app.until("its methods", lambda: app.pages()[field].get("title") == "Ready")
    app.until("a common page to take the text", lambda: app.run("insert", "two\nlines", "--window", window, "--page", field, "--submit")[0] == 0)
    app.until("its Return", lambda: app.call(field, "d.said") == [[["Enter", False, False]], "two\nlines\n"])
    app.ask("session", "close", "--target", app.session(field), "--json")

    os.makedirs(app.home + "/notes")
    with open(app.home + "/notes/b.md", "w") as f:
        f.write("# One\n\n## Two\n")
    with open(app.home + "/notes/a.txt", "w") as f:
        f.write("one\n")
    # `t` in the tree opens the list of headings, and `A` a note on the file.
    for name, letter, text, notes in (("b.md", "t", "Two", []), ("a.txt", "A", "two\nlines", ["two\nlines"])):
        review = app.ask("review", "open", "--folder", app.home + "/notes", "--json")["id"]
        page = next(i for i, p in app.pages().items() if p.get("review") == review)
        app.ask("session", "overlay", "open-file", name, "--target", app.session(page), "--json")
        app.until("the review", lambda: app.pages()[page]["state"] == "loaded")
        with socket.socket(socket.AF_UNIX) as wire:
            wire.connect(app.home + "/state/agterm.sock")
            wire.sendall(json.dumps({"cmd": "window.input", "args": {"kind": "commit", "text": letter}}).encode() + b"\n")
            assert json.loads(wire.makefile().readline())["ok"], "no key"
        insert = lambda: app.run("insert", text, "--window", window, "--page", page, "--submit")

        def types():
            said = insert()
            assert said[0] != 2, said
            return said[0] == 0

        app.until(f"the field of {name} to take the text", types)
        app.until(f"the notes of {name}", lambda: [n["text"] for n in app.ask("review", "show", review, "--json")["review"]["draft"]["notes"]] == notes)
        app.until(f"the field of {name} to be gone", lambda: insert()[0] == 1)
        app.ask("review", "cancel", review, "--json")


def main():
    exe, ctl = (os.path.abspath(p) for p in sys.argv[1:3])
    home = tempfile.mkdtemp(prefix="agc", dir="/tmp")
    app = App(exe, ctl, home)
    try:
        try_review(app)
        try_dress(app)
        try_insert(app)
        try_all(app)
        code = 0
        print("ok: calls of pages, a page under review, a new tint, and text for a note", flush=True)
    except BaseException:
        code = 1
        app.log.flush()
        print(open(app.log.name).read()[-4000:], traceback.format_exc(), file=sys.stderr, flush=True)
    finally:
        app.process.terminate()  # calls that wait then end
        try:
            app.process.wait(10)
        except subprocess.TimeoutExpired:
            app.process.kill()
            app.process.wait()
        shutil.rmtree(home, ignore_errors=True)
    os._exit(code)  # callers may still wait in their threads, and the end of Python trips over them


if __name__ == "__main__":
    main()
