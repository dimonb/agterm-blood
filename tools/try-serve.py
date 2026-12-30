#!/usr/bin/env python3
"""Tries a built app as a server without windows, on Linux and macOS: python3 tools/try-serve.py build/agterm-blood

It uses a shell in it over the control socket and stops it, and checks that a system with one thread gets a message and exit
code 1. Each server has a home, settings and state of its own in a temporary folder and is stopped by its own process, so a
running app is not touched. Every wait has a limit; when something fails, what the server said is printed.
"""
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time

WAIT_S = 30


class Server:
    def __init__(self, exe, home, threads=None):
        self.socket = home + "/state/agterm.sock"
        os.mkdir(home + "/state", 0o700)
        open(home + "/config.toml", "w").close()
        env = {k: v for k, v in os.environ.items() if not k.startswith(("AGTERM_", "BLOOD_", "XDG_"))}
        env.update(HOME=home, SHELL="/bin/sh", AGTERM_BLOOD_STATE_DIR=home + "/state", AGTERM_BLOOD_HIDDEN="1", AGTERM_BLOOD_HOLD="0")
        if threads:
            env["BLOOD_THREADS"] = threads
        self.log = open(home + "/log", "w+")
        self.process = subprocess.Popen([exe, "--config", home + "/config.toml", "--serve"], env=env, cwd=home,
                                        stdin=subprocess.DEVNULL, stdout=self.log, stderr=self.log)

    def said(self):
        with open(self.log.name) as f:
            return f.read()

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


def one_thread(server):
    code = server.process.wait(WAIT_S)
    assert code == 1, f"with one thread the server ended with {code}"
    assert server.said().startswith("agterm-blood: ") and "BLOOD_THREADS=2" in server.said(), "no message about the thread"


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__.splitlines()[0])
    exe = os.path.abspath(sys.argv[1])
    for name, check, threads in [("a shell over the socket", use_a_shell, None), ("one thread", one_thread, "1")]:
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
