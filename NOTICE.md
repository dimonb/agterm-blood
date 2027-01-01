# Notices

agterm-blood started as a copy of `apps/bterm` from [Blood](https://github.com/anomalyco/blood) at
`9d1841f6e698513356450b7b159a465e2552be44`, MIT licensed; see `LICENSE-blood`.

Its behavior, control protocol and command names follow [agterm](https://github.com/umputun/agterm), MIT licensed; see
`packaging/agterm/LICENSE`. From agterm at `65b07d6a9e005c6e3eb9b2d78194514c689b9be6` come the agent skill and the agent
status scripts in `packaging/agterm`, with changes that fit them to this app (in the scripts, one comment), and from there,
from `ae60bac8b92e07fc7d4ad177ac850f8bf6999caf`, from `922c52d027ba17efc09d2ba63c730cb1d9819410` and from `4b799194cabc7459658e5f584ca3aa2bdcb76530` the help and error texts
of `agbloodctl`. What `packaging/Info.plist` says when a program asks
for a permission is agterm's with this app's name, and so is the text of the welcome dialog, but for the sentence on who needs
the command line tool. The code of `agbloodctl` (`ctl/`) is this project's own.

The terminal themes in `src/theme_data.blood` are those of
[iTerm2-Color-Schemes](https://github.com/mbadolato/iTerm2-Color-Schemes), release `release-20261019-151001-86a776d`, the one
that agterm ships too. The collection is MIT licensed, see `LICENSE-themes`; the rights to a single theme are its author's.
The theme `agterm` is agterm's own.
