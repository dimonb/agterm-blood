#!/usr/bin/env python3
"""Asks two built apps the same requests and compares their answers byte for byte, for a change that must not alter any:
python3 tools/same-answers.py old/build/agterm-blood build/agterm-blood [seed]

Each app runs hidden, with a home, settings and state of its own in a temporary folder, and is stopped by its own process, so a
running app is not touched. First comes one good request for each command, then for each command its request with an argument
left out, spoiled or added, and with other targets; the seed says which. Only ids, times and the folder may differ: an id is
compared by when it came first. What would reach out of the app is left out: Finder, the browser's storage, and ssh, which is
a program that fails.
"""
import json
import os
import random
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time
from collections import Counter

WAIT_S = 30
# Some answers wait for the user: a request that has none by now counts as one without, if the app still answers others.
LATE_S = 5
# A run in which fewer commands get a good answer shows little.
GOOD_LEAST = 130
ID = re.compile(r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")
TIMES = re.compile(r'"(\w+At|\w+Since|\w*Until|ts|now)":-?([0-9]+)[0-9.eE+]*')
NUMBERS = re.compile(r'"(idleMs|pid)":[0-9]+')
# What a shell or the clock may still change is asked again until both say the same, SETTLE_S at most.
SETTLE_S = 1
HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


class App:
    def __init__(self, exe):
        # Not in $TMPDIR: the path of a socket has to be short.
        self.home = os.path.realpath(tempfile.mkdtemp(prefix="same-", dir="/tmp"))
        os.makedirs(self.home + "/state", 0o700)
        open(self.home + "/config.toml", "w").close()
        with open(self.home + "/page.html", "w") as f:
            f.write("<p>page</p>")
        with open(self.home + "/notes.md", "w") as f:
            f.write("# Notes\n")
        # A shell that says the same whenever it is looked at: it echoes nothing. A command given to it still runs.
        with open(self.home + "/shell", "w") as f:
            f.write('#!/bin/sh\nfor a; do [ "$a" != -c ] || exec /bin/sh "$@"; done\nstty -echo\nprintf "a word\\nanother word\\n"\nexec sleep 100000\n')
        os.chmod(self.home + "/shell", 0o700)
        env = {k: v for k, v in os.environ.items() if not k.startswith(("AGTERM_", "BLOOD_", "XDG_"))}
        env.update(HOME=self.home, SHELL=self.home + "/shell", AGTERM_BLOOD_STATE_DIR=self.home + "/state", AGTERM_BLOOD_HIDDEN="1",
                   AGTERM_BLOOD_HOLD="0", AGTERM_BLOOD_SSH="/usr/bin/false")
        self.log = open(self.home + "/log", "w+")
        self.process = subprocess.Popen([os.path.abspath(exe), "--config", self.home + "/config.toml"], env=env, cwd=self.home,
                                        stdin=subprocess.DEVNULL, stdout=self.log, stderr=self.log)
        self.ids = {}
        self.known = {}
        self.last = self.gone = "none"

    def ask(self, line, late=False):
        """The answer as it came, and with its ids, times and folder replaced."""
        with socket.socket(socket.AF_UNIX) as s:
            s.settimeout(LATE_S if late else WAIT_S)
            s.connect(self.home + "/state/agterm.sock")
            s.sendall(line.encode() + b"\n")
            try:
                raw = s.makefile("rb").readline().decode()
            except TimeoutError:
                assert late, f"{self.process.args[0]} (process {self.process.pid}) hangs: no answer to {line}"
                self.ask('{"cmd":"version"}')
                return "", "no answer yet"
        if re.search(r'"cmd": "(ask|pick)\.open"', line) and (made := ID.search(raw)):
            self.last = made.group()
        if '"cmd": "session.close"' in line and '"ok":true' in raw and (closed := ID.search(line)):
            self.gone = closed.group()
        said = ID.sub(lambda m: f"<id {self.ids.setdefault(m.group().lower(), len(self.ids))}{'' if m.group().islower() else ' upper'}>", raw)
        said = TIMES.sub(lambda m: f'"{m.group(1)}":<{len(m.group(2))} digits>', NUMBERS.sub(r'"\1":<number>', said))
        return raw, said.replace(self.home, "<home>")

    def request(self, cmd, target, args):
        """The line with this app's own ids for `$name` in it."""
        line = {"cmd": cmd}
        if target is not None:
            line["target"] = target
        line["args"] = args
        return re.sub(r"\$([a-z]+[0-9]?)", lambda m: self.known.get(m.group(1), "no-" + m.group(1)), json.dumps(line, ensure_ascii=False))

    def learn(self):
        """What there is now, by names: windows, and the front one's sessions and workspaces."""
        windows = json.loads(self.ask('{"cmd":"window.list"}')[0])["result"]["windows"]
        places = json.loads(self.ask('{"cmd":"tree"}')[0])["result"]["tree"]["workspaces"]
        rows = [s for p in places for s in p["sessions"]]
        self.known = {"home": self.home, "last": self.last, "gone": self.gone, "op": "11111111-2222-4333-8444-555555555555"}
        self.known.update({f"w{i}": w["id"] for i, w in enumerate(windows)})
        self.known.update({f"p{i}": p["id"] for i, p in enumerate(places)})
        self.known.update({f"s{i}": s["id"] for i, s in enumerate(rows)})
        self.known.update({f"t{i}": s["surfaces"][0]["paneID"] for i, s in enumerate(rows) if s.get("surfaces")})
        self.known.update({f"r{i}": s["surfaces"][1]["paneID"] for i, s in enumerate(rows) if len(s.get("surfaces", [])) > 1})
        return sum(w["open"] for w in windows), len(rows)

    def stop(self):
        if self.process.poll() is None:
            self.process.terminate()
            try:
                self.process.wait(WAIT_S)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()
        self.log.close()
        shutil.rmtree(self.home, ignore_errors=True)


# One request for each command: its target and its arguments.
GOOD = {
    "version": (None, {}), "tree": (None, {}), "events.read": (None, {"run": "$op", "after": 0, "limit": 5}), "config.reload": (None, {}),
    "theme.set": (None, {"name": "Nord"}), "theme.list": (None, {}), "restore.mode": (None, {"mode": "rerun"}), "restore.capture": (None, {}),
    "restore.clear": (None, {}), "browser.links": (None, {}), "clipboard.set": ("$s0", {"text": "clip"}),
    "keymap.run": ("$s0", {"name": "nothing"}), "keymap.run.pane": ("$s0", {"name": "nothing", "pane": "left"}), "quick": (None, {"mode": "show"}),
    "quick.type": (None, {"text": "x"}), "quick.text": (None, {"lines": 3}),
    "session.new": (None, {"name": "one", "cwd": "/", "tint": "red"}), "session.go": (None, {"to": "next"}), "session.select": ("$s1", {}),
    "session.duplicate": ("$s0", {"noSelect": True}), "session.rename": ("$s0", {"name": "a \"name\"\t\u00e9"}),
    "session.move": ("$s0", {"workspace": "$p1"}), "session.close": ("$s2", {"undoable": True}), "session.close.checked": ("$s2", {"window": "$w0", "expectCompanions": []}),
    "session.terminate": ("$s2", {"undoable": True}), "session.undo": ("$gone", {}), "recent.list": (None, {}), "recent.open": (None, {}), "recent.clear": (None, {}),
    "session.page": ("$s0", {"html": "$home/page.html"}), "session.companion.page": ("$s0", {"html": "$home/page.html"}),
    "session.companion.new": ("$s0", {"name": "mate", "cwd": "/"}), "session.companion.duplicate": ("$s0", {}),
    "session.companion.move": ("$s2", {"parent": "$s0", "index": 0}), "session.companion.promote": ("$s1", {}), "session.companion.convert": ("$s2", {"parent": "$s0"}),
    "session.flag": ("$s0", {"mode": "on"}), "session.tint": ("$s0", {"mode": "set", "tint": "blue", "tintOn": ["name"]}),
    "session.status": ("$s0", {"status": "active", "text": "at work", "color": "#112233"}), "session.context": ("$s0", {"mode": "set", "text": "about"}),
    "session.info": ("$s0", {"mode": "set", "text": "line", "pane": "left"}), "session.progress": ("$s0", {"mode": "set", "percent": 40, "pane": "left"}),
    "session.snooze": ("$s1", {"for": "4h", "wake": "never"}), "notify": ("$s0", {"title": "t", "body": "b"}),
    "session.type": ("$s0", {"text": "echo word\n"}), "session.text": ("$s0", {"lines": 5}), "session.copy": ("$s0", {}), "session.paste": ("$s0", {}),
    "session.paste.text": ("$s0", {"text": "pasted"}), "session.search": ("$s0", {"text": "word", "to": "next"}),
    "session.background": ("$s0", {"kind": "color", "colorHex": "#223344", "opacity": 0.5}), "session.restart": ("$s0", {"pane": "left", "command": "cat"}),
    "session.restore": ("$s0", {"mode": "set", "command": "true"}), "session.scratch": ("$s0", {"mode": "on"}), "session.focus": ("$s0", {"pane": "left"}),
    "session.resize": ("$s0", {"ratio": 0.4}), "session.split": ("$s0", {"mode": "on", "axis": "vertical"}), "session.split.close.pane": ("$s0", {"paneID": "$r0"}),
    "surface.zoom": ("surface:$s0:left", {"mode": "show"}), "surface.cursor": ("$s0", {}), "session.hud.open": ("$s0", {"message": "m", "detail": "d"}),
    "session.hud.update": ("$s0", {"message": "n"}), "session.overlay.open": ("$s0", {"command": "cat", "sizePercent": 60}),
    "session.overlay.resize": ("$s0", {"sizePercent": 70}), "session.overlay.navigate": ("$s0", {"to": "back"}), "session.overlay.submit": ("$s0", {"value": "v"}),
    "session.overlay.search": ("$s0", {"text": "x"}), "session.overlay.result": ("$s0", {}), "session.overlay.files": ("$s0", {"to": "1"}), "session.overlay.changes": ("$s0", {"to": "next"}),
    "workspace.new": (None, {"name": "place", "tint": "green"}), "workspace.filter": (None, {"mode": "on"}), "workspace.go": (None, {"to": "next"}),
    "workspace.focus": ("$p0", {"mode": "on"}), "workspace.select": ("$p0", {}), "workspace.rename": ("$p0", {"name": "other"}), "workspace.move": ("$p0", {"to": "top"}),
    "workspace.delete": ("$p1", {}), "workspace.tint": ("$p0", {"mode": "set", "tint": "red"}), "workspace.flag": ("$p0", {"mode": "on"}),
    "window.new": (None, {"name": "more"}), "window.go": (None, {"to": "next"}), "window.select": ("$w1", {}), "window.close": ("$w1", {}),
    "window.rename": ("$w0", {"name": "title"}), "window.delete": ("$w1", {}), "window.move": ("$w0", {"x": 40, "y": 40}), "window.resize": ("$w0", {"width": 900, "height": 600}),
    "window.minimize": ("$w0", {"mode": "on"}), "dashboard": (None, {"targets": ["$s0", "nope", "$s1:left"], "fontSize": 9}), "palette.open": (None, {"query": "new"}),
    "window.input": (None, {"kind": "move", "x": 5, "y": 5}), "window.screenshot": ("$w0", {"path": "$home/shot.png"}),
    "insert": (None, {"window": "$w0", "ask": "$last", "text": "x"}), "insert.submit": (None, {"window": "$w0", "page": "$s0", "text": "x"}),
    "sidebar": (None, {"mode": "show"}), "sidebar.mode": (None, {"mode": "flagged"}), "sidebar.width": (None, {"sidebarWidth": 240}), "sidebar.density": (None, {"mode": "compact"}),
    "sidebar.workspace-weight": (None, {"mode": "bold"}), "sidebar.flagged-layout": (None, {"mode": "flat"}),
    "sidebar.projection.set": (None, {"name": "list", "sessions": ["$s0", "$s1"]}), "sidebar.projection.show": (None, {"name": "list"}),
    "sidebar.projection.delete": (None, {"name": "list"}), "sidebar.panel.open": (None, {"html": "$home/page.html", "height": 120}),
    "sidebar.panel.height": (None, {"height": 150}), "ask.open": ("$s0", {"title": "Sure?", "message": "Really", "buttons": [{"id": "y", "label": "Yes"}, {"id": "n", "label": "No"}], "pane": "left"}),
    "ask.agent": ("$s0", {"title": "Sure?", "buttons": [{"id": "y", "label": "Yes"}], "pane": "left"}), "ask.result": ("$last", {}), "ask.cancel": ("$last", {}),
    "question.answer": (None, {"paneID": "$s0", "question": "q", "button": "b"}), "question.presence": (None, {"paneID": "$s0", "viewer": "v"}),
    "pick.open": (None, {"prompt": "Which", "items": [{"id": "a", "label": "A"}, {"id": "b", "label": "B"}]}), "pick.result": ("$last", {}), "pick.cancel": ("$last", {}),
    "msg.send": (None, {"recipients": ["$s0:$t0", "nope:left", "$s1:left", "$s0:$op"], "body": "hello \"you\""}), "msg.read": (None, {"identity": "$s0:$t0"}),
    "msg.ack": (None, {"identity": "$s0:$t0", "ids": ["$op"]}), "remote.menu": (None, {"mode": "attach", "host": "studio"}),
    "session.remote.new": (None, {"host": "studio"}), "zmx.attach": ("$op", {"host": "studio"}), "zmx.attach.group": ("$op", {"host": "studio", "workspaceName": "far"}),
    "window.remote.open": (None, {"host": "studio"}), "zmx.screen": (None, {"name": "agb-x"}), "zmx.kill": ("$s0", {"pane": "left", "force": True}),
    "zmx.kill.pane": ("$s0", {"pane": "left", "paneID": "$op", "force": True}), "zmx.reset": (None, {"force": True}),
    "job.started": (None, {"id": "1", "pid": "2"}), "job.done": (None, {"id": "1", "code": 1}), "remote.done": (None, {"id": "1", "state": "ok", "text": "{}"}),
    "remote.state": (None, {"id": "1", "state": "ok", "text": "{}"}), "remote.run": ("$op", {}), "remote.page": ("$op", {}), "remote.file": ("$op", {"path": "$home/notes.md"}),
    "remote.clear": ("$s0", {"reason": "key", "daemon": "x"}), "catalog.op": ("$op", {}),
}
# What has to be there first, and is asked again before every request of the command. NONE_OVER comes only
# before its first one: hundreds of new web views in a short time can keep the power service of the Mac busy, and an app that opens its
# first one then hangs.
SPLIT, OVER, PAGE, TEXT = ("session.split", "$s0", {"mode": "on"}), ("session.overlay.open", "$s0", {"command": "exec sleep 100000"}), ("session.overlay.open", "$s0", {"html": "$home/page.html"}), ("session.overlay.open", "$s0", {"textFile": "$home/notes.md"})
NONE_OVER, PANEL = ("session.overlay.close", "$s0", {}), ("sidebar.panel.open", None, {"html": "$home/page.html"})
ASK, PICK = ("ask.open", *GOOD["ask.open"]), ("pick.open", *GOOD["pick.open"])
NO_ASK, NO_PICK = ("ask.cancel", "$last", {}), ("pick.cancel", "$last", {})
ESCAPE = ("window.input", None, {"kind": "key", "key": 27})
FIRST = {
    "session.focus": [SPLIT], "session.resize": [SPLIT], "session.swap": [SPLIT], "session.split.close": [SPLIT], "session.split.close.pane": [SPLIT],
    "session.undo": [("session.close", "$s2", {"undoable": True})], "restore.capture": [("restore.mode", None, {"mode": "rerun"})],
    "session.copy": [("session.selectall", "$s0", {})], "msg.read": [("msg.send", None, {"recipients": ["$s0:$t0"], "body": "a \"b\" \u00e9"})],
    "ask.open": [NO_ASK], "ask.result": [ASK], "ask.cancel": [ASK], "pick.open": [ESCAPE, NO_PICK], "pick.result": [ESCAPE, PICK], "pick.cancel": [ESCAPE, PICK],
    "insert": [ESCAPE, ("ask.cancel", "$last", {}), ("ask.open", "$s0", {"title": "Name?", "input": "line", "style": "gui", "timeout": 60})],
    "session.overlay.open": [NONE_OVER], "session.overlay.hide": [PAGE], "session.overlay.show": [PAGE], "session.overlay.toggle": [PAGE],
    "session.overlay.resize": [NONE_OVER, OVER], "session.overlay.text": [NONE_OVER, OVER], "session.overlay.close": [OVER],
    **{"session.overlay." + w: [NONE_OVER, PAGE] for w in ("page", "reload", "navigate", "submit", "expand")},
    **{"session.overlay." + w: [NONE_OVER, TEXT] for w in ("search", "wrap", "follow", "files", "changes", "copy")},
    **{"sidebar.panel." + w: [PANEL] for w in ("close", "reload", "collapse", "expand", "height")},
}
LEFT_OUT = {"browser.clear", "session.reveal", "install.done"}
SPOILED = ["", "nope", "active", "scratch", "right", "toggle", "clear", "off", 7, -1, 0.5, True, None, [], ["nope"], {"a": 1}, "$s1", "$op", "a\u0000b"]
ADDED = ["window", "pane", "paneID", "mode", "to", "name", "text", "workspace", "workspaceName", "after", "before", "parent", "targets", "follow", "select", "tint", "page",
         "createWorkspace", "command", "index", "full", "width", "height", "sizePercent", "all", "lines", "ack", "host", "viewer", "markdown", "html", "color", "timeout", "style"]
TARGETS = [None, "nope", "active", "root", "", "$s0", "$s1", "$p0", "$w0", "$op", "surface:$s0:left", "surface:$s0:nope"]


def commands():
    with open(HERE + "/src/commands.blood") as f:
        return [c for c in re.findall(r'CmSpec \{ name: "([^"]+)"', f.read()) if c not in LEFT_OUT]


def spoiled(cmd, rng):
    target, args = GOOD.get(cmd, ("active", {}))
    out = [(target, {}), ("nope", args), (None, args), (target, {**args, "window": "nope"}), (target, {**args, "window": "$w0"})]
    for key in args:
        out.append((target, {k: v for k, v in args.items() if k != key}))
        out.append((target, {**args, key: rng.choice(SPOILED)}))
    for _ in range(8):
        out.append((rng.choice(TARGETS) if rng.random() < 0.4 else target, {**args, rng.choice(ADDED): rng.choice(SPOILED)}))
    return out


def tell(asked, said):
    at = max(len(os.path.commonprefix(said)) - 60, 0)
    print(f"differs: {asked}\n  old: {said[0][at:at + 300].strip()}\n  new: {said[1][at:at + 300].strip()}", flush=True)


def main():
    if len(sys.argv) not in (3, 4):
        sys.exit(__doc__.splitlines()[0])
    rng = random.Random(int(sys.argv[3]) if len(sys.argv) == 4 else 1)
    apps, differ, waits, good, refusals = [], [], [], Counter(), set()

    def both(cmd, target, args):
        lines = [a.request(cmd, target, args) for a in apps]
        end = time.monotonic() + SETTLE_S
        while True:
            said = [a.ask(line, late=True)[1] for a, line in zip(apps, lines)]
            again = cmd in ("tree", "session.text", "surface.cursor", "events.read", "session.overlay.text", "session.overlay.page", "zmx.tree")
            if said[0] == said[1] or not again or time.monotonic() > end:
                break
            time.sleep(0.05)
        asked = f"{cmd} {target} {json.dumps(args)}"
        if said[0] != said[1]:
            differ.append(asked)
            tell(asked, said)
        if said[0] == "no answer yet":
            waits.append(asked)
        elif said[0].startswith('{"ok":true'):
            good[cmd] += 1
        else:
            refusals.add(said[0])
        for a in apps:
            assert a.process.poll() is None, f"an app ended after {asked}:\n{open(a.log.name).read()[-3000:]}"

    def settle():
        """Waits for the pages to load, and learns what there is."""
        end = time.monotonic() + SETTLE_S * 5
        while any('"state":"loading"' in a.ask('{"cmd":"tree"}')[0] for a in apps) and time.monotonic() < end:
            time.sleep(0.02)
        for a in apps:
            a.learn()

    def populate():
        """Enough windows, workspaces and sessions for the next command, the same in both."""
        for _ in range(4):
            have = [a.learn() for a in apps]
            assert have[0] == have[1], f"the apps went apart: {have}"
            if have[0][0] < 2:
                both("window.new", None, {})
            elif have[0][1] < 3:
                both("session.new", None, {"workspaceName": "more", "createWorkspace": True})
            else:
                break

    try:
        for exe in sys.argv[1:3]:
            apps.append(App(exe))
        for a in apps:
            end = time.monotonic() + WAIT_S
            while True:
                try:
                    a.learn()
                    break
                except (FileNotFoundError, ConnectionRefusedError):
                    assert a.process.poll() is None and time.monotonic() < end, f"no answer from {a.process.args[0]}:\n{open(a.log.name).read()[-3000:]}"
                    time.sleep(0.1)
        asked = 0
        for turn in ("good", "spoiled"):
            for cmd in commands():
                populate()
                for n, (target, args) in enumerate([GOOD.get(cmd, ("active", {}))] if turn == "good" else spoiled(cmd, rng)):
                    for before in FIRST.get(cmd, []):
                        if n == 0 or before != NONE_OVER:
                            both(*before)
                    if cmd in FIRST:
                        settle()
                    both(cmd, target, args)
                    asked += 1
                both("tree", None, {})
        for line in ["", "{", "[1]", "{}", '{"cmd":7}', '{"cmd":"nope"}', '{"cmd":"tree","target":7}', '{"cmd":"session.text","target":"active"}']:
            said = [a.ask(line)[1] for a in apps]
            asked += 1
            if said[0] != said[1]:
                differ.append(line)
                tell(line, said)
    finally:
        for a in apps:
            a.stop()
    print("no answer yet from either:", "; ".join(waits) or "none")
    print("never answered with a yes:", ", ".join(c for c in commands() if not good[c]))
    print(f"{asked} requests, {len(good)} commands with a good answer, {len(refusals)} different refusals, {len(differ)} answers differ")
    if len(good) < GOOD_LEAST:
        print(f"that is too little to show anything: at least {GOOD_LEAST} commands should get a good answer")
    sys.exit(1 if differ or len(good) < GOOD_LEAST else 0)


main()
