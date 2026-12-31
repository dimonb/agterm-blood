#!/usr/bin/env python3
"""Tries a built app as a server without windows, on Linux and macOS: python3 tools/try-serve.py build/agterm-blood

It uses a shell in it over the control socket, stops it and starts it again with what it saved, finds a shell again that went on
meanwhile, reads a folder of it as a Files page on another Mac does, asks how its pages ended, and checks that a system with one thread gets a message and
exit code 1. Each server has a home, settings and state of its own in a temporary folder and is stopped by its own process, so a
running app is not touched. Every wait has a limit; when something fails, what the server said is printed.
"""
import json
import os
import re
import select
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import uuid

WAIT_S = 30


class Server:
    def __init__(self, exe, home, threads=None, hold="0"):
        self.exe, self.home = exe, home
        self.socket = home + "/state/agterm.sock"
        os.makedirs(home + "/state", 0o700, exist_ok=True)
        open(home + "/config.toml", "w").close()
        env = {k: v for k, v in os.environ.items() if not k.startswith(("AGTERM_", "BLOOD_", "XDG_"))}
        env.update(HOME=home, SHELL="/bin/sh", AGTERM_BLOOD_STATE_DIR=home + "/state", AGTERM_BLOOD_HIDDEN="1", AGTERM_BLOOD_HOLD=hold)
        if threads:
            env["BLOOD_THREADS"] = threads
        self.log = open(home + "/log", "a+")  # a second start on this home adds to it
        self.process = subprocess.Popen([exe, "--config", home + "/config.toml", "--serve"], env=env, cwd=home,
                                        stdin=subprocess.DEVNULL, stdout=self.log, stderr=self.log)

    def said(self):
        """What all servers and shell holders of this home said."""
        said = ""
        for name in [self.log.name, self.home + "/state/hold/holders.log"]:
            if os.path.exists(name):
                with open(name) as f:
                    said += f.read()
        return said

    def ask(self, cmd, target=None, **args):
        with socket.socket(socket.AF_UNIX) as s:
            s.settimeout(WAIT_S)
            s.connect(self.socket)
            s.sendall(json.dumps({"cmd": cmd, "args": args, **({"target": target} if target else {})}).encode() + b"\n")
            line = s.makefile("rb").readline()
        answer = json.loads(line)
        assert answer["ok"], f"{cmd}: {answer}"
        return answer["result"]

    def until(self, what, check):
        end = time.monotonic() + WAIT_S
        while time.monotonic() < end:
            assert self.process.poll() is None, f"the server ended with {self.process.returncode} before: {what}"
            try:
                if check():
                    return
            except (FileNotFoundError, ConnectionRefusedError):
                pass  # not listening yet
            time.sleep(0.1)
        raise AssertionError(f"not within {WAIT_S} s: {what}")


def use_a_shell(server):
    server.until("a session in the tree", lambda: any(w["sessions"] for w in server.ask("tree")["tree"]["workspaces"]))
    server.ask("session.type", text="echo word-$((6*7))\n")
    server.until("the word in the shell", lambda: "word-42" in server.ask("session.text")["text"])
    server.process.terminate()
    code = server.process.wait(WAIT_S)
    assert code == 0, f"stopped, the server ended with {code}"


def start_again(server):
    def shown(s):
        windows = [w["id"] for w in s.ask("window.list")["windows"] if w["open"]]
        return windows, [[r["id"] for p in s.ask("tree", window=w)["tree"]["workspaces"] for r in p["sessions"]] for w in windows]

    server.until("a session in the tree", lambda: any(shown(server)[1]))
    server.ask("window.new")
    server.until("a session in both windows", lambda: [len(rows) for rows in shown(server)[1]] == [1, 1])
    before = shown(server)
    server.process.terminate()
    server.process.wait(WAIT_S)
    again = Server(server.exe, server.home)
    try:
        again.until("a window", lambda: shown(again)[0])
        assert shown(again) == before, f"it had {before} and came back with {shown(again)}"
    finally:
        again.process.kill()
        again.process.wait()
        again.log.close()


def shell_goes_on(server):
    def text(s):
        return s.ask("session.text", all=True)["text"]

    server.process.kill()
    server.process.wait()
    server.log.close()
    servers = []
    try:
        servers.append(Server(server.exe, server.home, hold="1"))
        servers[0].until("a session in the tree", lambda: any(w["sessions"] for w in servers[0].ask("tree")["tree"]["workspaces"]))
        servers[0].ask("session.type", text="echo word-$((6*7)) shell-$$ own-${MallocLargeCache-none}\n")
        servers[0].until("the words in the shell", lambda: re.search(r"word-42 shell-\d+ own-", text(servers[0])))
        said = re.search(r"word-42 shell-(\d+) own-(.*)", text(servers[0]))
        assert said[2].strip() == "none", f"the shell has the holder's variable: {said[0]}"
        servers[0].process.terminate()
        servers[0].process.wait(WAIT_S)
        servers.append(Server(server.exe, server.home, hold="1"))
        servers[1].until("what the shell said before", lambda: said[0] in text(servers[1]))
        servers[1].ask("session.type", text="echo again-$$\n")
        servers[1].until("the same shell", lambda: f"again-{said[1]}" in text(servers[1]))
    finally:
        for s in servers:
            if s.process.poll() is None:
                s.process.kill()
                s.process.wait()
            s.log.close()
        end_shells(server.home + "/state/hold")


def end_shells(folder):
    for name in os.listdir(folder) if os.path.isdir(folder) else []:
        with socket.socket(socket.AF_UNIX) as s:
            s.settimeout(WAIT_S)
            try:
                s.connect(f"{folder}/{name}")
                s.sendall(bytes([4, 0, 0, 0, 0]))  # HD_KILL without data
                while s.recv(65536):
                    pass
            except OSError:
                pass  # no socket, or its shell is gone


class Folder:
    """`__folder` of a page that the server has offered, and what it says: see src/far_wire.blood."""

    def __init__(self, server, item, offer, first=b""):
        env = {k: v for k, v in os.environ.items() if not k.startswith(("AGTERM_", "BLOOD_", "XDG_"))}
        env.update(HOME=server.home, AGTERM_BLOOD_STATE_DIR=server.home + "/state")
        # What it is asked first is there before it starts, as behind a slow ssh.
        ours, its = os.pipe()
        os.write(its, first)
        self.asks = os.fdopen(its, "wb", buffering=0)
        self.process = subprocess.Popen([server.exe, "__folder", item, str(offer)], env=env, cwd=server.home, stdin=ours,
                                        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        os.close(ours)
        self.came = b""

    def more(self, seconds):
        """Whether something came in this time."""
        if not select.select([self.process.stdout], [], [], seconds)[0]:
            return False
        new = os.read(self.process.stdout.fileno(), 65536)
        assert new, "the end of __folder"
        self.came += new
        return True

    def take(self, size):
        end = time.monotonic() + WAIT_S
        while len(self.came) < size:
            assert time.monotonic() < end, "__folder says nothing"
            self.more(1)
        out, self.came = self.came[:size], self.came[size:]
        return out

    def line(self):
        """The next line that is more than a sign of life."""
        while True:
            line = b""
            while not line.endswith(b"\n"):
                line += self.take(1)
            if line != b"{}\n":
                return json.loads(line)

    def ask(self, *questions, **question):
        self.asks.write(b"".join(json.dumps(q).encode() + b"\n" for q in questions or [question]))

    def answer(self):
        """The number of the next whole answer, its JSON and the rest of it."""
        while True:
            head, data = self.line(), b""
            assert "sizes" in head, head
            while len(data) < sum(head["sizes"]):
                piece = self.line()
                if "drop" in piece:
                    break
                data += self.take(piece["piece"])
            else:
                return head["n"], json.loads(data[:head["sizes"][0]]), data[head["sizes"][0]:]

    def close(self):
        self.asks.close()
        self.process.kill()
        self.process.wait()
        self.process.stdout.close()


def folder_from_afar(first):
    # What another Mac shows of a server needs shells of their own.
    first.process.kill()
    first.process.wait()
    server = Server(first.exe, first.home, hold="1")
    try:
        read_from_afar(server)
    finally:
        server.process.kill()
        server.process.wait()
        server.log.close()
        end_shells(server.home + "/state/hold")


def read_from_afar(server):
    root = os.path.realpath(server.home) + "/files"
    os.makedirs(root + "/in")
    for name, text in [("a.txt", "one\n"), ("in/b.txt", "two\n"), ("big.txt", "x" * 3_000_000)]:
        with open(f"{root}/{name}", "w") as f:
            f.write(text)
    with open(server.home + "/secret", "w") as f:
        f.write("secret")
    os.symlink("../secret", root + "/out")
    server.until("a session in the tree", lambda: any(w["sessions"] for w in server.ask("tree")["tree"]["workspaces"]))
    session = [s["id"] for w in server.ask("tree")["tree"]["workspaces"] for s in w["sessions"]][0]
    viewer, says = str(uuid.uuid4()), {"rows": [{"session": session, "leads": [], "since": 1}]}
    seen = lambda: server.ask("zmx.tree", viewer=viewer, says=json.dumps(says))
    seen()
    server.ask("session.overlay.open", session, folder=root)
    page = seen()["remote"]["views"][0]
    assert page["kind"] == "page", page
    # An offer that nobody takes ends after 30 s.
    says["views"] = [{"id": page["id"], "offer": page["offer"], "did": "open"}]
    seen()
    helpers = []

    def start(*args, **more):
        helpers.append(Folder(server, *args, **more))
        return helpers[-1]

    try:
        # Why there is no answer is said, also to one that has asked already.
        refused = start(page["id"], page["offer"] + 1, first=b'{"n":1,"do":"list","root":"/"}\n')
        assert refused.line() == {"error": "this page is closed"}, "another reason"
        far = start(page["id"], page["offer"])
        # With nothing to do it says once that it lives, and then nothing for a while.
        far.more(WAIT_S)
        end = time.monotonic() + 2
        while time.monotonic() < end:
            seen()
            far.more(0.2)
        assert far.came == b"{}\n", f"{len(far.came)} bytes in 2 s with nothing to say"
        far.ask(n=1, do="list", root=root, open=["in"])
        n, said, names = far.answer()
        assert n == 1 and said["root"] == root and b"f--in/b.txt\0" in names, (said, names)
        far.ask(n=2, do="file", root=root, path="big.txt")
        assert len(far.answer()[2]) == 3_000_000, "not the whole file"
        for path, place in [("out", root), ("../secret", root), ("secret", server.home), ("a.txt", "/")]:
            far.ask(n=3, do="file", root=place, path=path)
            n, said, data = far.answer()
            assert n == 3 and said.get("why") and not data, (path, place, said, data)
        seen()
        # A question for a file goes before a list that waits with it.
        far.ask({"n": 4, "do": "list", "root": root, "anew": True}, {"n": 5, "do": "file", "root": root, "path": "a.txt"})
        assert [far.answer()[0], far.answer()[0]] == [5, 4], "the list came first"
        server.ask("session.overlay.close", session)
        assert far.line() == {"error": "this page is closed"}, "another reason"
        assert far.process.wait(WAIT_S) == 0
    finally:
        for h in helpers:
            h.close()


def pages_end(server):
    server.until("a session in the tree", lambda: any(w["sessions"] for w in server.ask("tree")["tree"]["workspaces"]))
    with open(server.home + "/a.html", "w") as f:
        f.write("<p>one")
    how = lambda page: server.ask("session.overlay.result", page=page)["pageOutcome"]
    for cmd, args, last in [("session.overlay.submit", {"value": "yes"}, {"outcome": "submitted", "value": "yes"}), ("session.close", {}, {"outcome": "dismissed"})]:
        made = server.ask("session.companion.page", "active", html=server.home + "/a.html")
        page = made["pageID"]
        assert how(page) == {"pageID": page, "outcome": "pending"}, how(page)
        server.ask(cmd, made["id"], **args)
        server.until("how the page ended", lambda: how(page) == {"pageID": page, **last})


def one_thread(server):
    code = server.process.wait(WAIT_S)
    assert code == 1, f"with one thread the server ended with {code}"
    assert server.said().startswith("agterm-blood: ") and "BLOOD_THREADS=2" in server.said(), "no message about the thread"


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__.splitlines()[0])
    exe = os.path.abspath(sys.argv[1])
    for name, check, threads in [("a shell over the socket", use_a_shell, None), ("a second start", start_again, None),
                                 ("a shell that goes on", shell_goes_on, None), ("a folder from afar", folder_from_afar, None), ("how pages end", pages_end, None), ("one thread", one_thread, "1")]:
        # Not in $TMPDIR: the path of a socket has to be short.
        home = tempfile.mkdtemp(prefix="serve-", dir="/tmp")
        try:
            server = Server(exe, home, threads)
            try:
                check(server)
                print("ok:", name)
            except Exception as err:
                sys.exit(f"failed: {name}: {err or type(err).__name__}\n-- the server said:\n{server.said()}")
            finally:
                if server.process.poll() is None:
                    server.process.kill()
                    server.process.wait()
                server.log.close()
        finally:
            shutil.rmtree(home, ignore_errors=True)


if __name__ == "__main__":
    main()
