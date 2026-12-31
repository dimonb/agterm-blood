#!/usr/bin/env python3
"""Has a page that another Mac shows send events, on macOS: python3 tools/try-emits.py build/agterm-blood build/agbloodctl

Two hidden apps stand for the two Macs, and a script for ssh, which runs the command as the other one. The connection is cut while an event is
on its way, a page floods it, and once the other Mac answers with what is no answer. Each app has a home, settings, state and socket of its own in a temporary folder and is stopped by its
own process, so a running app is not touched. Every wait has a limit.
"""
import importlib.machinery
import importlib.util
import json
import os
import shutil
import signal
import socket
import statistics
import subprocess
import sys
import tempfile
import threading
import time
import traceback

sys.dont_write_bytecode = True  # what it loads from this folder leaves nothing behind
HERE = os.path.dirname(os.path.abspath(__file__))


def load(name):
    loader = importlib.machinery.SourceFileLoader(name.replace("-", "_"), f"{HERE}/{name}.py")
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(module)
    return module


App = load("try-calls").App
end_shells = load("try-serve").end_shells

# Nobody can call a page of another Mac, so it does everything by itself and says in its title what came of it.
COMMON = r"""
const what = work => Promise.resolve().then(work).then(() => 'taken', e => String(e.message ?? e))
const post = body => webkit.messageHandlers.agtermCalls.postMessage(body)
// The timers of a page that nobody sees are held up.
const pause = ms => new Promise(go => { const end = performance.now() + ms, c = new MessageChannel; c.port1.onmessage = () => performance.now() < end ? c.port2.postMessage(0) : (c.port1.close(), go()); c.port2.postMessage(0) })
"""

FIRST = """<!doctype html><title>Loading</title><script type="module">""" + COMMON + r"""
const nest = n => { let v = 0; for (let i = 0; i < n; i++) v = [v]; return v }
const said = [
  await what(() => agterm.emit('test.data', {b: [1.5, null, '\u2028é'], page: 'x'})), await what(() => agterm.emit('test.bare')),
  await what(() => agterm.emit('a b.c')), await what(() => agterm.emit('test.no', nest(65))), await what(() => post({event: 'test.no', data: '1}\n{"ok":true'})),
  await what(() => post({token: 't', names: ['t.a']})), await what(async () => (await agterm.expose('t', {a() {}}))()),
  await new Promise(done => {
    addEventListener('message', e => done(e.data), {once: true})
    const frame = document.createElement('iframe')
    frame.srcdoc = `<script>webkit.messageHandlers.agtermCalls.postMessage({event: 'test.no'}).then(() => 'let in', e => String(e.message ?? e)).then(t => parent.postMessage(t, '*'))<\/script>`
    document.body.append(frame)
  }),
]
document.title = JSON.stringify(said.map(s => s.slice(0, 40)))
</script>"""

TICKS = """<!doctype html><title>Loading</title><script type="module">""" + COMMON + r"""
const out = {taken: 0, broken: [], why: []}
for (let i = 0; ; i++) {
  const said = await what(() => agterm.emit('test.tick', {i}))
  if (said === 'taken') out.taken++
  else { out.broken.push(i); if (!out.why.includes(said)) out.why.push(said) }
  document.title = JSON.stringify(out)
  await pause(150)
}
</script>"""

GOES = """<!doctype html><title>Loading</title><script>location.href = 'goes2.html'</script>"""

GOES2 = """<!doctype html><title>Loading</title><script type="module">""" + COMMON + """
document.title = JSON.stringify([await what(() => agterm.emit('test.other')), await what(() => post({event: 'test.other'}))])
</script>"""

# WebKit halts a page that nobody sees some 7 s after its last sign of life, at home as well. So this one ends before that, and changes no
# title meanwhile: that would have the Mac speak to the other one, and hide an answer that is stuck.
FLOOD = """<!doctype html><title>Loading</title><script type="module">""" + COMMON + r"""
const long = JSON.stringify(Array.from({length: 8000}, (_, i) => i % 10)), all = [], out = {taken: 0, refused: 0}
for (const end = performance.now() + 3500; performance.now() < end; await pause(20)) for (let i = 0; i < 5; i++)
  all.push(post({event: 'test.flood', data: i ? '1' : long}).then(() => out.taken++, () => out.refused++))
await Promise.all(all)
document.title = JSON.stringify(out)
</script>"""


class Mac(App):
    def __init__(self, exe, ctl, home, more):
        os.makedirs(home, 0o700)
        super().__init__(exe, ctl, home, more)

    def say(self, cmd, **args):
        with socket.socket(socket.AF_UNIX) as wire:
            wire.settimeout(30)
            wire.connect(self.home + "/state/agterm.sock")
            wire.sendall(json.dumps({"cmd": cmd, "args": args}).encode() + b"\n")
            return json.loads(wire.makefile().readline())

    def events(self, kinds=("page",)):
        start, items = self.say("events.read")["result"]["events"], []
        after = "0"
        while True:
            batch = self.say("events.read", run=start["run"], after=str(after), kinds=list(kinds), limit=1000)
            assert batch["ok"], batch
            items += batch["result"]["events"]["items"]
            if batch["result"]["events"]["next"] == after:
                return items
            after = batch["result"]["events"]["next"]

    def title(self):
        return next((p.get("title", "") for p in self.pages().values()), "")

    def out(self):
        """What the page says in its title. KeyError while it has said nothing."""
        for p in self.pages().values():
            if p.get("title", "")[:1] in ("[", "{"):
                return json.loads(p["title"])
        raise KeyError("no title yet")


def waits(macs, seconds):
    """How long a request takes on each of them, in ms, one after the other: it waits for the main thread as a key does."""
    out = [None] * len(macs)

    def one(i):
        out[i] = waited(macs[i], seconds)
    threads = [threading.Thread(target=one, args=(i,)) for i in range(len(macs))]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    return out


def waited(mac, seconds):
    out, end = [], time.monotonic() + seconds
    while time.monotonic() < end:
        since = time.monotonic()
        mac.say("window.list")
        out.append((time.monotonic() - since) * 1000)
        time.sleep(0.01)
    out.sort()
    return f"median {statistics.median(out):.1f}, 99 % {out[int(len(out) * .99)]:.1f}, longest {out[-1]:.1f}", statistics.median(out)


def play(host, here, folder):
    os.makedirs(host.home + "/site")
    for name, text in {"first.html": FIRST, "ticks.html": TICKS, "flood.html": FLOOD, "site/goes.html": GOES, "site/goes2.html": GOES2}.items():
        with open(f"{host.home}/{name}", "w") as f:
            f.write(text)
    for mac in (host, here):
        mac.until("an answer", lambda: mac.ask("tree", "--json")["tree"]["workspaces"][0]["sessions"])
    session = host.ask("tree", "--json")["tree"]["workspaces"][0]["sessions"][0]["id"]
    host.until("the session in the list", lambda: session in here.run("zmx", "tree", "studio", "--json")[1])
    row = here.ask("zmx", "attach", "studio", session, "--json")["id"]

    def show(name, *more):
        def led():
            here.run("session", "lead", "--target", row)
            return host.ask("session", "overlay", "open", "--html", f"{host.home}/{name}", "--js", *more, "--target", session, "--json")
        page = led()["pageID"]
        here.until(f"{name} on the other Mac", lambda: any(p.get("replica") for p in here.pages().values()))
        return page

    def cut(still):
        with open(folder + "/follow") as f:
            follow = int(f.read().split()[-1])
        os.kill(follow, signal.SIGSTOP)
        time.sleep(still)
        os.kill(follow, signal.SIGKILL)

    def close():
        host.ask("session", "overlay", "close", "--target", session, "--json")
        here.until("no page", lambda: not here.pages())

    def of(page):
        return [e for e in host.events() if e["payload"]["page"] == page]

    time.sleep(1)  # the first claim of the lead
    page = show("first.html")
    here.until("what came of its events", here.out)
    said = here.out()
    assert said[:2] == ["taken"] * 2 and said[2].startswith("emit: the event name") and all(s.startswith("emit: the data") for s in said[3:5]), said
    assert said[5:] == ["invalid registration", "taken", "requests from frames are refused"], said
    got = [e["payload"] for e in of(page)]
    assert [(p["event"], p.get("data", "none")) for p in got] == [("test.data", {"b": [1.5, None, "\u2028é"], "page": "x"}), ("test.bare", "none")], got
    assert len({p["instance"] for p in got}) == 1 and all(e["session"] == session for e in of(page)) and here.events() == [], got
    close()

    # The document that a page goes to is not the one that was opened there.
    page = show("site/goes.html", "--cwd", host.home + "/site", "--navigation")
    here.until("the second document", here.out)
    assert here.out() == ["the page closed or loaded another document"] * 2 and not of(page), (here.out(), of(page))
    close()

    # An event that is on its way when the connection goes: the far end stands still, takes nothing more, and is gone.
    page = show("ticks.html")
    here.until("some events", lambda: here.out()["taken"] > 5)
    cut(1)
    here.until("the page hears of it", lambda: any("was lost" in why for why in here.out()["why"]))
    before = here.out()["taken"]
    here.until("events on the new connection", lambda: here.out()["taken"] > before + 5)
    out = here.out()
    numbers = [e["payload"]["data"]["i"] for e in of(page)]
    assert len(numbers) == len(set(numbers)) and numbers == sorted(numbers), numbers
    # Only of the one under way at the cut the answer alone can have been lost.
    assert set(numbers) & set(out["broken"]) <= {out["broken"][0]}, (numbers, out)
    assert set(range(out["taken"] + len(out["broken"]))) - set(out["broken"]) <= set(numbers), (numbers, out)
    instances = [e["payload"]["instance"] for e in of(page)]
    assert len(set(instances)) == 2 and len([1 for a, b in zip(instances, instances[1:]) if a != b]) == 1, instances
    close()
    print("a cut connection:", json.dumps(out), flush=True)

    # Past the page's own script, without end.
    host.ask("session", "status", "blocked", "--target", session, "--json")
    rest = waits((host, here), 2)
    page = show("flood.html")
    flooded = waits((host, here), 2)
    assert here.title() == "Loading", "the flood ended before the measurement"
    for name, (still, usual), (busy, median) in zip(("the Mac that opened it", "the Mac that shows it"), rest, flooded):
        print(f"{name}, ms: at rest {still}; in a flood {busy}", flush=True)
        assert median < 2 * usual + 5, (median, usual)
    here.until("the end of the flood", here.out)
    flood = here.out()
    assert len(of(page)) == flood["taken"] <= 40 + 10 * 6 and flood["refused"] > flood["taken"], (len(of(page)), flood)
    assert any(e["payload"].get("status") == "blocked" for e in host.events(["status"]))
    print("a flood:", json.dumps(flood), flush=True)
    close()

    # Made on the other Mac and shown here, its events there have the id that the one who asked was told.
    made = here.ask("session", "overlay", "open", "--companion", "--html", f"{host.home}/first.html", "--js", "--target", row, "--json")
    assert made["pageID"] in here.pages() and made["originPageID"] in host.pages(), made
    host.until("its events there", lambda: len(of(made["originPageID"])) == 2)
    # How it ends only that Mac knows, and nobody is told here that it was dismissed.
    there = host.session(made["originPageID"])
    def ended(mac):
        return "".join(mac.run("session", "overlay", "result", "--page", made["pageID"], "--json")[1:])
    assert "alone knows how it ended" in ended(here), ended(here)
    host.ask("session", "overlay", "submit", "--target", there, "--value", "yes", "--json")
    # It goes 20 s after the first word of that at the soonest, and with what that Mac says every 10 s.
    here.until("the end of its row", lambda: made["pageID"] not in here.pages(), 60)
    assert "submitted" in ended(host) and "no such page" in ended(here), (ended(host), ended(here))
    print("a companion:", sorted(made), flush=True)

    # A Mac that answers with what is no answer does nothing to this one.
    page = show("ticks.html")
    here.until("some events", lambda: here.out()["taken"] > 2)
    open(folder + "/lies", "w").close()
    cut(0)
    here.until("answers that are none", lambda: {"invalid reply", "refused"} <= set(here.out()["why"]))
    print("a Mac that lies:", json.dumps(here.out()["why"]), flush=True)


def main():
    exe, ctl = (os.path.abspath(p) for p in sys.argv[1:3])
    folder = tempfile.mkdtemp(prefix="age", dir="/tmp")
    host_home = folder + "/host"
    ssh = folder + "/ssh"
    with open(ssh, "w") as f:
        f.write(f"""#!/bin/sh
for last; do :; done
case "$last" in *__follow*)
    echo $$ >> {folder}/follow
    [ -e {folder}/lies ] && {{ {folder}/lies.sh "$last"; exit; }};;
esac
exec /usr/bin/env -i HOME={host_home} PATH=/usr/bin:/bin SHELL=/bin/sh TERM="$TERM" AGTERM_BLOOD_STATE_DIR={host_home}/state /bin/sh -c "$last"
""")
    os.chmod(ssh, 0o700)
    lies = folder + "/lies.sh"
    with open(lies, "w") as f:
        f.write(f"""#!/bin/sh
/usr/bin/env -i HOME={host_home} PATH=/usr/bin:/bin SHELL=/bin/sh AGTERM_BLOOD_STATE_DIR={host_home}/state /bin/sh -c "$1" | sed -l -e 's/\\("n":[0-9]*[02468],"line":"\\){{\\\\"ok\\\\":true}}/\\1{{\\\\"ok\\\\":false,\\\\"error\\\\":7}}/g' -e 's/{{\\\\"ok\\\\":true}}/{{\\\\"ok\\\\":null}}/g'
""")
    os.chmod(lies, 0o700)
    macs, code = [], 1

    def stopped(number, _):
        raise SystemExit(128 + number)

    for number in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGPIPE):
        signal.signal(number, stopped)
    try:
        macs.append(Mac(exe, ctl, host_home, {"AGTERM_BLOOD_HOLD": "1"}))
        os.makedirs(host_home + "/.local/bin")
        os.symlink(exe, host_home + "/.local/bin/agterm-blood")
        macs.append(Mac(exe, ctl, folder + "/here", {"AGTERM_BLOOD_SSH": ssh}))
        play(*macs, folder)
        code = 0
        print("ok: events of a page that another Mac shows", flush=True)
    except BaseException:
        for mac in macs:
            mac.log.flush()
            print(open(mac.log.name).read()[-3000:], file=sys.stderr)
        print(traceback.format_exc(), file=sys.stderr, flush=True)
    finally:
        for mac in reversed(macs):
            mac.process.terminate()
            try:
                mac.process.wait(10)
            except subprocess.TimeoutExpired:
                mac.process.kill()
                mac.process.wait()
        end_shells(host_home + "/state/hold")
        shutil.rmtree(folder, ignore_errors=True)
    sys.exit(code)


if __name__ == "__main__":
    main()
