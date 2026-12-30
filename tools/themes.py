#!/usr/bin/env python3
"""Writes src/theme_data.blood from ghostty-themes.tgz of a release of https://github.com/mbadolato/iTerm2-Color-Schemes.

    curl -LO https://github.com/mbadolato/iTerm2-Color-Schemes/releases/download/release-20261019-151001-86a776d/ghostty-themes.tgz
    python3 -I tools/themes.py ghostty-themes.tgz src/themes.blood > src/theme_data.blood

It is the release that ghostty 1.4.0 is built with, and so agterm. A name that src/themes.blood has already is left out.
What the collection has no color for is worked out here: how strongly a selection covers the text, found text, links.
A cursor or a selection that can hardly be told from what is under it gets another color. The collection's color of selected
text is not used: this app has none.
"""
import hashlib
import re
import sys
import tarfile

SHA256 = "ab2513e316372c45c9f86e3e511aebdbfa6c39fa03c210096b19152fe288505b"

# agterm's own theme: agterm/Resources/themes/agterm, MIT licensed.
AGTERM = {
    "palette": "353535 d25252 a5c261 ffc66d 2774c7 d197d9 bed6ff eeeeec 6a6a6a c96363 c2e075 e1e48b 8ab7d9 efb5f7 dcf4ff ffffff".split(),
    "background": "303030", "foreground": "ffffff", "cursor-color": "d6d6d6", "cursor-text": "999999",
    "selection-background": "5b5b5b",
}
KEYS = ["background", "foreground", "cursor-color", "cursor-text", "selection-background"]


def rgb(h):
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))


def hexed(c):
    return "%02x%02x%02x" % tuple(round(x) for x in c)


def mix(under, over, a):
    return tuple(u + (o - u) * a for u, o in zip(under, over))


def light(c):
    line = [x / 255 / 12.92 if x / 255 <= 0.04045 else ((x / 255 + 0.055) / 1.055) ** 2.4 for x in c]
    return 0.2126 * line[0] + 0.7152 * line[1] + 0.0722 * line[2]


def contrast(a, b):
    x, y = sorted((light(a), light(b)), reverse=True)
    return (x + 0.05) / (y + 0.05)


def is_dark(c):
    return c[0] * 299 + c[1] * 587 + c[2] * 114 < 128000


def strongest(steps, bg, over, fg, least):
    """The strongest cover that leaves the text readable."""
    for a in steps:
        if contrast(fg, mix(bg, over, a)) >= least:
            return a
    return steps[-1]


def read(text, name):
    t = {"palette": [None] * 16}
    for line in text.splitlines():
        if not line.strip() or line.startswith("#"):
            continue
        key, value = (p.strip() for p in line.split("=", 1))
        if key == "palette":
            n, color = value.split("=")
            if int(n) < 16:
                t["palette"][int(n)] = color.lstrip("#").lower()
        else:
            t[key] = value.lstrip("#").lower()
    for c in t["palette"] + [t.get(k) for k in KEYS]:
        if not c or not re.fullmatch("[0-9a-f]{6}", c):
            sys.exit("%s: a color is missing or malformed" % name)
    return t


def packed(t):
    bg, fg, cursor, inner, sel = (rgb(t[k]) for k in KEYS)
    ansi = [rgb(c) for c in t["palette"]]
    dark = is_dark(bg)
    if contrast(cursor, bg) < 1.2:
        cursor = fg
    if contrast(cursor, inner) < 1.2:
        inner = bg if contrast(cursor, bg) >= contrast(cursor, fg) else fg
    # A selection in the color of the background would not be seen.
    step = 0
    while contrast(sel, bg) < 1.35 and step < 20:
        step += 1
        sel = tuple(round(x) for x in mix(sel, fg, 0.06))
    least = min(4.5, contrast(fg, bg) * 0.6)
    alpha = strongest([0.75, 0.65, 0.55, 0.45, 0.35, 0.25], bg, sel, fg, least)
    amber = (216, 168, 56) if dark else (255, 200, 40)
    found = mix(bg, amber, strongest([0.35, 0.3, 0.25, 0.2], bg, amber, fg, least))
    at = mix(bg, amber, strongest([0.65, 0.55, 0.45, 0.4], bg, amber, fg, min(3.0, least)))
    link = next((ansi[i] for i in (4, 12, 6, 14) if contrast(ansi[i], bg) >= 3), fg)
    return "".join(hexed(c) for c in [fg, bg, cursor, inner, sel, found, at, link] + ansi) + "%02d" % round(alpha * 100)


def main():
    archive, ours = sys.argv[1:3]
    raw = open(archive, "rb").read()
    if hashlib.sha256(raw).hexdigest() != SHA256:
        sys.exit("%s is not the release this was written for" % archive)
    text = open(ours, encoding="utf-8").read()
    first = re.search(r"TH_FIRST: \[str; (\d+)\] = \[(.*?)\]", text)
    own = re.search(r"TH_OWN: \[\(str, str\); (\d+)\] = \[\n(.*?)\n\]", text, re.S)
    taken = {n.lower() for n in re.findall(r'"([^"]+)"', first.group(2)) + re.findall(r'\("([^"]+)", "', own.group(2))}
    if len(taken) != int(first.group(1)) + int(own.group(1)):
        sys.exit("the names in %s cannot be read" % ours)
    themes = {"agterm": AGTERM}
    with tarfile.open(archive) as tar:
        for m in tar:
            name = m.name.split("/")[-1]
            if m.isfile() and name.lower() not in taken:
                if not re.fullmatch(r"[ -~]+", name) or re.search(r'[,:"\\$]', name) or name != name.strip():
                    sys.exit("a name that a config cannot hold: %r" % name)
                themes[name] = read(tar.extractfile(m).read().decode("utf-8"), name)
    names = sorted(themes, key=str.lower)
    if len({n.lower() for n in names}) != len(names):
        sys.exit("two names differ in case alone")
    n = len(names)
    print("/// Written by tools/themes.py, do not edit: the terminal themes of")
    print("/// https://github.com/mbadolato/iTerm2-Color-Schemes, release-20261019-151001-86a776d, and agterm's own; see NOTICE.md.")
    print("namespace bterm\n")
    print("/// By name, without regard to case.")
    print("priv const TD_NAMES: [str; %d] = [" % n)
    for name in names:
        print('    "%s",' % name)
    print("]\n")
    print("/// Of each: text, background, cursor, text under the cursor, selection, found text, the found text one is at, links and")
    print("/// the 16 ANSI colors, each as RRGGBB, then how strongly the selection covers, in percent.")
    print("priv const TD_COLORS: [str; %d] = [" % n)
    for name in names:
        print('    "%s",' % packed(themes[name]))
    print("]")


main()
