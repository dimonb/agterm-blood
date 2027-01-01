#!/usr/bin/env python3
"""Presses Control-Tab in pages of a hidden app on macOS: python3 tools/try-ctrl-tab.py build/agterm-blood build/agbloodctl

The tests of Blood have no web view, and what a page does with a key only WebKit tells. The keys go to the page through its window, and
what is held with them through the app, as from a keyboard. The app is that of `try-calls.py`, with a folder of its own.
"""
import importlib.machinery
import importlib.util
import json
import os
import shutil
import socket
import sys
import tempfile
import time
import traceback

HERE = os.path.dirname(os.path.abspath(__file__))


def load(name):
    loader = importlib.machinery.SourceFileLoader(name.replace("-", "_"), f"{HERE}/{name}.py")
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(module)
    return module


calls = load("try-calls")
same = calls.same

# Says each key in its title. What it keeps and how long it thinks is in the address.
PAGE = """<!doctype html><title>[]</title><script>
const said = [], keeps = %s, busy = %d
const say = e => {
  const key = (e.type === 'keydown' ? 'down ' : 'up ') + e.key + (e.ctrlKey ? ' ctrl' : '') + (e.shiftKey ? ' shift' : '') + (e.repeat ? ' again' : '')
  said.push(key)
  document.title = JSON.stringify(said)
  if (e.type === 'keydown' && e.key === 'Tab') {
    for (const end = performance.now() + busy; performance.now() < end;);
    if (keeps) e.preventDefault()
  }
}
addEventListener('keydown', say)
addEventListener('keyup', say)
</script>"""

TAB, LETTER, CTRL, SHIFT, AGAIN = 48, 0, 8, 2, 16


class Keys(calls.App):
    def say(self, cmd, target=None, **args):
        with socket.socket(socket.AF_UNIX) as wire:
            wire.settimeout(30)
            wire.connect(self.home + "/state/agterm.sock")
            wire.sendall(json.dumps({"cmd": cmd, "args": args, **({"target": target} if target else {})}).encode() + b"\n")
            return json.loads(wire.makefile().readline())

    def key(self, code, mods=0, up=False):
        answer = self.say("window.input", kind="page", key=code, mods=mods, up=up)
        assert answer["ok"], answer

    def held(self, mods):
        assert self.say("window.input", kind="mods", mods=mods)["ok"]

    def active(self):
        return next(s["id"] for w in self.ask("tree", "--json")["tree"]["workspaces"] for s in w["sessions"] if s["active"])

    def goes(self, session):
        self.ask("session", "select", "--target", session, "--json")
        self.until("the session", lambda: self.active() == session)
        time.sleep(0.3)  # the page gets the keyboard with the next frame

    def heard(self, page):
        return json.loads(self.pages()[page].get("title") or "[]")


def try_all(app):
    app.until("an answer", lambda: app.ask("tree", "--json"))
    shell = app.active()
    for name, keeps, busy in (("keeps", "true", 0), ("leaves", "false", 0), ("slow", "false", 500), ("plain", "true", 0)):
        with open(f"{app.home}/{name}.html", "w") as f:
            f.write(PAGE % (keeps, busy))
    page = {n: app.open(n + ".html", "--js", *([] if n == "plain" else ["--ctrl-tab"])) for n in ("keeps", "leaves", "slow", "plain")}
    row = {n: app.session(p) for n, p in page.items()}
    same("the tree", [app.pages()[page[n]].get("ctrlTab") for n in ("keeps", "plain")], [True, None])

    def begin(name):
        app.goes(shell)
        app.goes(row[name])

    begin("keeps")
    app.held(CTRL)
    app.key(TAB, CTRL)
    app.key(TAB, CTRL | AGAIN)
    app.key(TAB, CTRL | SHIFT)
    app.key(TAB, CTRL | SHIFT, up=True)
    app.held(0)
    want = ["down Control ctrl", "down Tab ctrl", "down Tab ctrl again", "down Tab ctrl shift", "up Tab ctrl shift", "up Control"]
    app.until("all of it in a page that keeps the key", lambda: app.heard(page["keeps"]) == want, 5)
    same("no session switched", app.active(), row["keeps"])

    begin("leaves")
    app.held(CTRL)
    app.key(TAB, CTRL)
    app.until("the page had it", lambda: "down Tab ctrl" in app.heard(page["leaves"]), 5)
    time.sleep(0.5)
    same("nothing before the release", app.active(), row["leaves"])
    app.held(0)
    app.until("the switcher went to the session before", lambda: app.active() == shell, 5)

    # The release comes before the page has answered: one session further, however many presses there were.
    for presses in (1, 2):
        begin("slow")
        app.held(CTRL)
        for _ in range(presses):
            app.key(TAB, CTRL)
        app.held(0)
        app.until("the late answer switches", lambda: app.active() == shell, 10)
        time.sleep(1)
        same("and only once", app.active(), shell)

    # What else the user does ends it.
    for what, do in (("a letter", lambda: app.key(LETTER)), ("another session and back", lambda: (app.goes(row["keeps"]), app.goes(row["slow"])))):
        begin("slow")
        app.held(CTRL)
        app.key(TAB, CTRL)
        app.held(0)
        do()
        time.sleep(1.5)
        same(what, app.active(), row["slow"])

    begin("plain")
    app.held(CTRL)
    app.key(TAB, CTRL)
    app.held(0)
    app.until("the switcher, for a page without the option", lambda: app.active() == shell, 5)
    same("which heard nothing", app.heard(page["plain"]), [])

    os.remove(app.home + "/keeps.html")
    app.goes(row["keeps"])
    app.run("session", "overlay", "reload", "--target", row["keeps"])
    app.until("a page that failed", lambda: app.pages()[page["keeps"]]["state"] == "failed", 10)
    begin("keeps")
    app.held(CTRL)
    app.key(TAB, CTRL)
    app.held(0)
    app.until("gives the key to the switcher", lambda: app.active() == shell, 5)


def main():
    exe, ctl = map(os.path.abspath, sys.argv[1:3])
    home = os.path.realpath(tempfile.mkdtemp(prefix="agct", dir="/tmp"))
    app = None
    try:
        app = Keys(exe, ctl, home)
        try_all(app)
        print("Control-Tab in pages: ok")
        return 0
    except Exception:
        traceback.print_exc()
        return 1
    finally:
        if app:
            app.process.terminate()
            app.process.wait(20)
        shutil.rmtree(home, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
