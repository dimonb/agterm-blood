#!/usr/bin/env python3
"""Tries a built app as a server without windows, on Linux and macOS: python3 tools/try-serve.py build/agterm-blood

It uses a shell in it over the control socket, stops it and starts it again with what it saved, finds a shell again that went on
meanwhile, and checks that a system with one thread gets a message and exit code 1. Each server has a home, settings and state of its own in a temporary folder and is
stopped by its own process, so a running app is not touched. Every wait has a limit; when something fails, what the server said
is printed.
"""
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time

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

    def ask(self, cmd, **args):
        with socket.socket(socket.AF_UNIX) as s:
            s.settimeout(WAIT_S)
            s.connect(self.socket)
            s.sendall(json.dumps({"cmd": cmd, "args": args}).encode() + b"\n")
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


def one_thread(server):
    code = server.process.wait(WAIT_S)
    assert code == 1, f"with one thread the server ended with {code}"
    assert server.said().startswith("agterm-blood: ") and "BLOOD_THREADS=2" in server.said(), "no message about the thread"


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__.splitlines()[0])
    exe = os.path.abspath(sys.argv[1])
    for name, check, threads in [("a shell over the socket", use_a_shell, None), ("a second start", start_again, None),
                                 ("a shell that goes on", shell_goes_on, None), ("one thread", one_thread, "1")]:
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


main()
