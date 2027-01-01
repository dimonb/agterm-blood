# Following agterm

agterm-blood repeats the behavior of [agterm](https://github.com/umputun/agterm) but shares no code with it, so there
is nothing to merge, save the agent skill and status scripts copied into `packaging/agterm`, now those of `65b07d6a`, and
agterm's own theme in `tools/themes.py`: its changes are read, sorted and turned into issues here.

## Where we are

**Base: [`65b07d6a`](https://github.com/umputun/agterm/commit/65b07d6a9e005c6e3eb9b2d78194514c689b9be6)**
(2026-12-31, v0.51.1 and 6 commits after it)

Everything in agterm up to the base has been looked at: it works here, has an issue, or was left out on purpose.
It does not mean that everything up to the base is done; what is missing is in the open issues.

| Base | agterm | Moved on | Tracking issue |
|---|---|---|---|
| `65b07d6a` | v0.51.1 + 6 | 2027-01-01 | [#597](https://github.com/dimonb/agterm-blood/issues/597) |
| `ae60bac8` | v0.51.0 + 3 | 2026-12-31 | [#574](https://github.com/dimonb/agterm-blood/issues/574) |
| `922c52d0` | v0.50.0 + 24 | 2026-12-29 | [#430](https://github.com/dimonb/agterm-blood/issues/430) |
| `4b799194` | v0.49.1 + 43 | 2026-12-27 | [#302](https://github.com/dimonb/agterm-blood/issues/302), the first full comparison |

## A round

### 1. Fix the range

In a clone of agterm, take the head of master as it is now and keep to it until the round ends:

    git fetch --tags origin
    BASE=65b07d6a NEW=$(git rev-parse origin/master)
    git describe --tags $NEW
    git log --reverse --oneline $BASE..$NEW

Open a tracking issue "agterm `BASE`..`NEW`" with every commit of that list as a checkbox.

### 2. Read the changes

What agterm promises is written down, so start there and open the code only where the text is not enough:

    git diff $BASE $NEW -- CHANGELOG.md site/docs.html site/commands.html .claude/rules plugins/agterm/skills

`CHANGELOG.md` may lag behind master, so go through the commits as well. Look at the control protocol first
(`ControlProtocol.swift`, `agtermctlKit`): `agbloodctl` in `ctl/` takes the same commands, options and exit codes, and an
installed agterm's own `agtermctl` may drive this app too.

### 3. Sort every commit

| Change in agterm | What to do |
|---|---|
| New feature or changed behavior | Search the issues, closed ones too. Update the one that covers it, else open a new one |
| Bug fix | Check whether we have the same bug, see below |
| Command, option, help or exit code of `agtermctl` | An issue for `ctl/`: its table is `ctl/src/table.blood` |
| Agent skill or status scripts (`plugins/agterm/skills`, `agterm/Resources/agent-status`) | Take them into `packaging/agterm` as below, and update the commit in `NOTICE.md` and at the top of this file |
| Its theme, or the ghostty it is built with | Take the release of the themes that this ghostty has into `tools/themes.py`, run it, and update `NOTICE.md` |
| iPhone app, push relay | Skip |
| Refactoring, tests, CI, docs, site, release | Skip, unless behavior changed along the way |

Write the outcome next to the commit in the tracking issue: an issue number, "works here", or "skipped" with the reason.
One commit may give several issues, one per thing that can be done on its own.

The skill has changes of our own all over, so merge its files with the commit named in `NOTICE.md` as the common ancestor:

    P=plugins/agterm/skills/agterm/SKILL.md
    git show $OLD:$P > old.md; git show $NEW:$P > new.md      # in the clone of agterm
    git merge-file --diff3 packaging/agterm/skill/SKILL.md old.md new.md

Then try each command and flag of the new text with `agbloodctl` in a hidden instance. What this app refuses or answers
otherwise is changed where the text says it, or named in the block at the top of `SKILL.md`; what is here by now leaves that block.
The description in the header has to stay under 1024 characters, or agents cut or refuse it.

### 4. Check bug fixes

The code is different, so a fix in agterm says nothing about us until it is checked:

1. Take from the commit and its tests how the bug shows itself.
2. No such feature here yet: add the case to that feature's issue, so that it is not built with the same bug.
3. The feature is here: reproduce the bug in a test, or in a hidden instance (see `CLAUDE.md`).
4. It reproduces: open an issue labeled `bug`, with the steps. It does not: write "not affected" and why.
5. It could not be checked (a real keyboard, a second Mac): open an issue labeled `needs check`.

### 5. Write the issues

The title says what to do. The body:

    **In agterm:** what it does.

    **Here:** what happens now.

    Source: link to the line in agterm at NEW, by full commit hash, and to the commit or PR

Labels: `enhancement` or `bug`, one `area: …`, and a size: `size: S` hours, `size: M` about a day, `size: L` several
days. Add `needs check` if it was found by reading the code only.

### 6. Move the base

When every commit of the range has an outcome:

1. Check `AGTERM-BUGS.md` against `NEW`: remove what agterm has fixed, update the commit named there.
2. In this file, set the new base and add a row on top of the table.
3. Commit it as "Follow agterm up to `NEW`" and close the tracking issue; the issues it led to stay open.

The base moves once the changes are sorted, without waiting for them to be built.
