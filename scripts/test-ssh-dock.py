"""Exercise SSH label dispatch and Kitty's terminal parser without a GUI or network."""

import os
import runpy
import subprocess
import tempfile
from pathlib import Path

from kitty.fast_data_types import Screen

root = Path(__file__).resolve().parents[1]
watcher = runpy.run_path(str(root / "darwin/ssh_dock.py"))
SessionRows = watcher["SessionRows"]
fit_host = watcher["fit_host"]

# Run the same offline checks with macOS Bash, Zsh and Homebrew Bash if installed.
shells = [["/bin/zsh", "-fic"], ["/bin/bash", "--noprofile", "--norc", "-ic"]]
for bash in ("/opt/homebrew/bin/bash", "/usr/local/bin/bash"):
    if Path(bash).is_file():
        shells.append([bash, "--noprofile", "--norc", "-ic"])
hook = str(root / "common/shell-functions/ssh.sh")
env = dict(os.environ, TERM="xterm-kitty", KITTY_WINDOW_ID="1", JM_KITTY_DOCK="1", SSH_CONNECTION="")
parse = 'source "$1" || exit 1; shift; if _ssh_destination "$@"; then printf "%s" "$REPLY"; fi'
cases = (
    (["demo-box"], "demo-box"),
    (["-p", "22", "-F", "test config", "jm@dock-test.invalid"], "dock-test.invalid"),
    (["-vv", "-p2200", "-J", "jump", "user@staging"], "staging"),
    (["-o", "HostName=real.example", "alias"], "alias"),
    (["--", "192.0.2.1"], "192.0.2.1"),
    (["ssh://user@[2001:db8::7]:2200"], "2001:db8::7"),
    (["ssh://example.org:2222"], "example.org"),
    (["host", "-t"], "host"),
    (["host", "uname"], ""),
    (["-NT", "tunnel"], ""),
    (["-G", "host"], ""),
    (["-o", "RemoteCommand=uptime", "host"], ""),
    (["-oRequestTTY=no", "host"], ""),
    (["-o", "ReQuEsTttY = no", "host"], ""),
    (["-i", "key file", "-o", "BatchMode=yes", "user@host"], "host"),
)
for shell in shells:
    for args, expected in cases:
        actual = subprocess.check_output([*shell, parse, "test", hook, *args],
                                         env=env, text=True, stderr=subprocess.PIPE)
        if actual != expected:
            raise AssertionError((shell, args, expected, actual))

# Exercise the real traps in a PTY, stubbing just title changes and ssh.
probe = r'''
source "$1" || exit 1
_ssh_ghostty_title() { echo "tab:$#:$1:$2" >> "$LOG"; echo "old title"; }
_ssh_rex_label() { echo "pane:$#:$1:$2" >> "$LOG"; echo "old title"; }
trap 'echo outer >> "$LOG"' EXIT
ssh other uptime
ssh -J relay ada@staging
'''
with tempfile.TemporaryDirectory() as directory:
    fake = Path(directory) / "ssh"
    fake.write_text('#!/bin/sh\necho "ssh:$*" >> "$LOG"\nexit 42\n')
    fake.chmod(0o755)
    log = Path(directory) / "calls"
    for shell in shells:
        for app, kind in (("ghostty", "tab"), ("rex", "pane")):
            test_env = dict(env, TERM_PROGRAM=app, TERM="xterm-256color", KITTY_WINDOW_ID="",
                            REX_BLOCK="block:test" if app == "rex" else "", LOG=str(log), PATH=directory)
            log.write_text("")
            master, slave = os.openpty()
            try:
                result = subprocess.run(
                    [*shell, probe, "test", hook],
                    env=test_env, stdin=slave, stdout=slave, stderr=slave, timeout=5)
            finally:
                os.close(slave)
                os.close(master)
            expected = ["ssh:other uptime", f"{kind}:1:🏘️ [staging]:",
                        "ssh:-J relay ada@staging", f"{kind}:2:🏘️ [staging]:old title", "outer"]
            if result.returncode != 42 or log.read_text().splitlines() != expected:
                raise AssertionError((shell, app, result.returncode, log.read_text()))

if fit_host("prod", 10) != "prod" or fit_host("abcdef", 10) != "abc…":
    raise AssertionError("host label width")

screen = Screen(None, 8, 26, 40)
session = SessionRows()


def feed(text):
    data = text.encode()
    buf = screen.test_create_write_buffer()
    buf[:len(data)] = data
    screen.test_commit_write_buffer(buf, data)
    screen.test_parse_written_data()


def check():
    # Only remote test content begins with R, including wrapped continuations.
    lines = [str(screen.visual_line(i)).strip() for i in range(screen.lines)]
    expected = tuple(i for i, text in enumerate(lines) if text.startswith("R"))
    actual = session.visible(screen, screen.lines)
    # Kitty runs optimized Python, so plain assert statements are skipped.
    if actual != expected:
        raise AssertionError((lines, expected, actual))


start = "\033]133;C\007"
feed("local\r\n" * 8 + "ssh alpha\r\n" + start + "R1\r\n\r\n   \r\nR2")
check()
feed("\r\033[2K")
check()
feed("R3\r\n" + "R" * 53)
screen.resize(6, 18)
check()
feed("\033[?1049h\033[H\033[2JRalt\r\n\r\nRbottom")
check()
feed("\033[?1049l\r\n" + "Rtext\r\n" * 16)
for offset in range(screen.historybuf.count + 1):
    screen.scroll_to_absolute(offset)
    check()
screen.scroll_to_absolute(0)
feed("Rmore\r\n" * 60)
check()

# Earlier sessions are local history for a new connection.
feed("\033]133;D\007\r\nlocal\r\nssh beta\r\n" + start + "Rnew")
session = SessionRows()
if session.visible(screen, screen.lines) != (screen.cursor.y,):
    raise AssertionError("previous connection labeled")

# The remote shell may emit its own prompt and command markers.
for banner in ("", "Rbanner\r\n"):
    screen = Screen(None, 8, 26, 40)
    session = SessionRows()
    feed(start + "previous session\r\nssh -J gateway user@staging\r\n" + start)
    check()
    feed(banner + "\033]133;A\007Rprompt\r\n" + start + "Routput")
    check()
    screen.resize(10, 18)
    check()

# A clear leaves earlier history intact even if the buffer was already full.
for length in (9, 80):
    screen = Screen(None, 8, 26, 40)
    session = SessionRows()
    feed("local\r\n" * length + start + "Rfirst")
    check()
    feed("\033[H\033[2JRafter-clear")
    screen.scroll_to_absolute(2)
    check()

# A dotfiles prompt already contains its own host label.
screen = Screen(None, 6, 70, 40)
session = SessionRows()
feed(start + "🏘️ [build] [amy@~] ➔ echo ok\r\nResult\r\n🌐 [prod] [amy@~] ➔ ")
check()
print("SSH argument, Ghostty and Rex label, and Kitty row tests passed.")
