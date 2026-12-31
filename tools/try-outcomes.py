#!/usr/bin/env python3
"""Asks from one Mac how pages on another one ended, on macOS: python3 tools/try-outcomes.py build/agterm-blood build/agbloodctl

Two hidden apps stand for the two Macs, and a script for ssh, as in tools/try-emits.py. Pages are submitted, closed on either Mac, and asked for
while the connection is gone, while the answer takes long, and while the other Mac answers with what is no answer.
"""
import importlib.machinery
import importlib.util
import json
import os
import signal
import subprocess
import sys

sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("try_emits", os.path.dirname(os.path.abspath(__file__)) + "/try-emits.py")
emits = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
loader.exec_module(emits)

PAGE = "<!doctype html><title>One</title>"


def play(host, here, folder):
    with open(f"{host.home}/one.html", "w") as f:
        f.write(PAGE)
    for mac in (host, here):
        mac.until("an answer", lambda: mac.ask("tree", "--json")["tree"]["workspaces"][0]["sessions"])
    session = host.ask("tree", "--json")["tree"]["workspaces"][0]["sessions"][0]["id"]
    host.until("the session in the list", lambda: session in here.run("zmx", "tree", "studio", "--json")[1])
    row = here.ask("zmx", "attach", "studio", session, "--json")["id"]
    waiting = []

    def questions():
        path = folder + "/questions"
        return len(open(path).readlines()) if os.path.exists(path) else 0

    def result(mac, page):
        code, out, err = mac.run("session", "overlay", "result", "--page", page, "--json")
        return code, json.loads(out)["result"]["pageOutcome"] if code != 1 or '"pending"' in out else out + err

    def blocks():
        """A companion there that a caller here waits for, once its row is here."""
        before = set(here.pages())
        caller = subprocess.Popen([here.ctl, "session", "overlay", "open", "--companion", "--html", f"{host.home}/one.html", "--block", "--target", row,
                                   "--socket", here.home + "/state/agterm.sock"], env=here.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        waiting.append(caller)
        here.until("its row", lambda: len(set(here.pages()) - before) == 1)
        page = (set(here.pages()) - before).pop()
        here.until("the outcome is open", lambda: result(here, page) == (1, {"pageID": page, "outcome": "pending"}))
        return caller, page

    def ended(caller):
        out, err = caller.communicate(timeout=60)
        return caller.returncode, out, err

    def on(name, text=""):
        with open(f"{folder}/{name}", "w") as f:
            f.write(text)

    def off(name):
        os.remove(f"{folder}/{name}")

    try:
        # An attached page names itself, and its outcome is that of the other Mac.
        made = host.ask("session", "overlay", "open", "--page", "--html", f"{host.home}/one.html", "--target", session, "--json")
        there = host.session(made["pageID"])
        said = here.ask("zmx", "attach", "studio", there, "--json")
        assert said["pageID"] == said["originPageID"] == made["pageID"] and set(said) == {"id", "pageID", "originPageID"}, said
        assert result(here, made["pageID"])[1]["outcome"] == "pending" and questions() == 0
        host.ask("session", "overlay", "submit", "--target", there, "--value", "attached", "--json")
        here.until("its outcome", lambda: result(here, made["pageID"]) == (0, {"pageID": made["pageID"], "outcome": "submitted", "value": "attached"}))

        # Submitted there with what JSON has to escape, closed there, closed here.
        value = 'yes "1"\n\u2028é'
        (first, one), (second, two), (third, three) = blocks(), blocks(), blocks()
        asked = questions()
        host.ask("session", "overlay", "submit", "--target", host.session(one), "--value", value, "--json")
        host.ask("session", "overlay", "close", "--target", host.session(two), "--json")
        here.ask("session", "close", "--target", here.session(three), "--json")
        said = ended(first), ended(second), ended(third)
        assert [(code, json.loads(out)["outcome"]) for code, out, _ in said] == [(0, "submitted"), (2, "dismissed"), (2, "dismissed")], said
        assert json.loads(said[0][1])["value"] == value and three in host.pages() and questions() == asked + 3, (said, questions(), asked)
        print("submitted, closed there, closed here:", [code for code, _, _ in said], flush=True)

        # The connection goes, and the page ends meanwhile. Nobody hears of a dismissal, and the outcome is there once that Mac is.
        caller, page = blocks()
        on("down")
        with open(folder + "/follow") as f:
            os.kill(int(f.read().split()[-1]), signal.SIGKILL)
        code, out, err = ended(caller)
        assert code == 1 and "studio cannot be asked how the page ended: the connection is lost" in err and "dismissed" not in out + err, (code, out, err)
        host.ask("session", "overlay", "submit", "--target", host.session(page), "--value", "late", "--json")
        assert result(here, page)[0] == 1
        off("down")
        here.until("the outcome after the connection is back", lambda: result(here, page) == (0, {"pageID": page, "outcome": "submitted", "value": "late"}), 60)
        print("a lost connection:", err.strip(), flush=True)

        # What is no answer is no outcome.
        caller, page = blocks()
        on("wrong", json.dumps({"ok": True, "result": {"pageOutcome": {"pageID": page, "outcome": "submitted", "value": {"a": 1}}}}) + "\n")
        host.ask("session", "overlay", "submit", "--target", host.session(page), "--value", "true", "--json")
        code, out, err = ended(caller)
        assert code == 1 and "the answer cannot be read" in err and not out, (code, out, err)
        off("wrong")
        assert result(here, page)[1]["value"] == "true"
        print("a Mac that lies:", err.strip(), flush=True)

        # An answer that takes long holds up its caller and nobody else.
        caller, page = blocks()
        usual = emits.waited(here, 2)
        asked = questions()
        on("slow")
        host.ask("session", "overlay", "submit", "--target", host.session(page), "--value", "slow", "--json")
        here.until("the question", lambda: questions() > asked)
        busy = emits.waited(here, 2)
        assert caller.poll() is None, "it did not wait"
        code, out, _ = ended(caller)
        assert code == 0 and json.loads(out)["value"] == "slow", (code, out)
        print(f"other requests, ms: at rest {usual[0]}; while one waits {busy[0]}", flush=True)
        assert busy[1] < 2 * usual[1] + 5, (busy, usual)
        off("slow")

        # A companion made there comes here by itself, and `tree` has its id. Nobody asks for it before its row here is gone, 20 s after its end.
        asked = questions()
        made = host.ask("session", "overlay", "open", "--companion", "--html", f"{host.home}/one.html", "--target", session, "--json")
        here.until("its row", lambda: made["pageID"] in here.pages())
        host.ask("session", "overlay", "submit", "--target", host.session(made["pageID"]), "--value", "unasked", "--json")
        here.until("the end of its row", lambda: made["pageID"] not in here.pages(), 60)
        assert questions() == asked, "it was asked for"
        assert result(here, made["pageID"])[0] == 1 or questions() == asked + 1
        here.until("its outcome", lambda: result(here, made["pageID"]) == (0, {"pageID": made["pageID"], "outcome": "submitted", "value": "unasked"}))
        print("a page that no script here made: its outcome after its row was gone", flush=True)
    finally:
        for caller in waiting:
            if caller.poll() is None:
                caller.kill()
                caller.wait()


if __name__ == "__main__":
    emits.main(play, "how pages of another Mac ended")
