#!/usr/bin/env python3
"""Kills a hidden app on macOS that opens reviews, and starts it again: python3 tools/try-held-review.py build/agterm-blood build/agbloodctl

What the app leaves on the disk when it dies, and the page in place of a review in a real web view. The app is that of `try-calls.py`,
with a folder of its own.
"""
import importlib.machinery
import importlib.util
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import traceback

HERE = os.path.dirname(os.path.abspath(__file__))
loader = importlib.machinery.SourceFileLoader("try_ctrl_tab", f"{HERE}/try-ctrl-tab.py")
keys = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
loader.exec_module(keys)
same = keys.same

ESCAPE = 53


class App(keys.Keys):
    def again(self):
        """Dies as at a crash, and starts over what is there."""
        args, env = self.process.args, dict(self.env, AGTERM_BLOOD_STATE_DIR=self.home + "/state", AGTERM_BLOOD_HIDDEN="1", AGTERM_BLOOD_HOLD="0")
        self.process.kill()
        self.process.wait(20)
        self.process = subprocess.Popen(args, env=env, cwd=self.home, stdin=subprocess.DEVNULL, stdout=self.log, stderr=self.log)
        self.until("an answer", lambda: self.ask("tree", "--json"))

    def marks(self):
        try:
            return sorted(os.listdir(self.home + "/state/opening-reviews"))
        except FileNotFoundError:
            return []

    def page(self, review):
        return next((p for p in self.pages().values() if (p.get("review") or "") == review), None)

    def state(self, review):
        page = self.page(review)
        return page and page["state"]

    def shoot(self, review, to):
        # A page of a busy Mac may take longer than the app waits for its picture.
        time.sleep(1)
        self.until("a picture", lambda: self.say("window.screenshot", path=to, page=self.page(review)["id"])["ok"])


def try_all(app, picture):
    app.until("an answer", lambda: app.ask("tree", "--json"))
    first = app.active()
    other = app.ask("session", "new", "--json")["id"]
    for name, text in (("plan.md", "# Plan\n\none\n"), ("log.txt", "1\n2\n")):
        with open(f"{app.home}/{name}", "w") as f:
            f.write(text)
    os.makedirs(app.home + "/tree/src")
    with open(app.home + "/tree/src/a.txt", "w") as f:
        f.write("a\n")
    time.sleep(2)  # the sessions are on the disk

    def review(target, *what):
        code, out, err = app.run("review", "open", *what, "--target", target)
        assert code == 0, out + err
        return out.strip()

    # One that has been open for long is opened again, one that is opening at the crash is not.
    app.goes(first)
    calm = review(first, app.home + "/log.txt")
    app.until("it is open", lambda: app.state(calm) == "loaded" and app.marks() == [])
    app.goes(other)
    hurt = review(other, app.home + "/plan.md")
    same("its mark", app.marks(), [hurt])
    app.again()
    app.until("the page in place of it", lambda: app.state(hurt) == "failed")
    page = app.page(hurt)
    assert "may stop again" in page["error"], page
    app.goes(first)
    app.until("the other one is as before", lambda: app.state(calm) == "loaded")
    app.goes(other)
    app.until("its mark alone stays", lambda: app.marks() == [hurt])
    if picture:
        app.shoot(hurt, picture)

    # Nobody opened it, so a second start holds it back again.
    app.again()
    app.until("it is held back again", lambda: app.state(hurt) == "failed")
    app.ask("session", "overlay", "reload", "--target", other, "--json")
    app.until("a reload opens it", lambda: app.state(hurt) == "loaded")
    app.until("and its mark goes", lambda: app.marks() == [])

    # A folder under review, and Esc in its place.
    code, out, err = app.run("review", "cancel", hurt)
    assert code == 0, out + err
    app.until("the place is free", lambda: app.page(hurt) is None)
    folder = review(other, "--folder", app.home + "/tree")
    same("the mark of the folder", app.marks(), [folder])
    app.again()
    app.goes(other)
    app.until("the folder is held back", lambda: app.state(folder) == "failed")
    if picture:
        app.shoot(folder, picture.replace(".png", "-folder.png"))
    time.sleep(1)
    app.key(ESCAPE)
    time.sleep(0.3)
    assert app.page(folder), "one press of Esc is a question"
    app.key(ESCAPE)
    app.until("the second cancels it", lambda: app.page(folder) is None and app.marks() == [])

    # A quit is no crash.
    last = review(other, app.home + "/plan.md")
    same("the last mark", app.marks(), [last])
    app.process.terminate()
    app.process.wait(20)
    same("after a quit", app.marks(), [])


def main():
    exe, ctl = map(os.path.abspath, sys.argv[1:3])
    home = os.path.realpath(tempfile.mkdtemp(prefix="aghr", dir="/tmp"))
    app = None
    try:
        app = App(exe, ctl, home)
        try_all(app, sys.argv[3] if len(sys.argv) > 3 else "")
        print("Reviews held back: ok")
        return 0
    except Exception:
        traceback.print_exc()
        return 1
    finally:
        if app and app.process.poll() is None:
            app.process.terminate()
            app.process.wait(20)
        shutil.rmtree(home, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
