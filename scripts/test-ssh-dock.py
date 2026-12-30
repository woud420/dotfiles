"""Exercise the SSH dock with Kitty's terminal parser without a GUI or network."""

import runpy
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from kitty.fast_data_types import Screen

root = Path(__file__).resolve().parents[1]
watcher = runpy.run_path(str(root / "darwin/ssh_dock.py"))
SessionRows = watcher["SessionRows"]
fit_host = watcher["fit_host"]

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

# Without an OSC marker, local rows still rewrap and remote rows enter history.
for resize in (True, False):
    screen = Screen(None, 8, 26, 40)
    session = SessionRows()
    feed("local-local-local-local\r\n" * (17 if resize else 80) + start + "Rfirst")
    check()
    feed("\033[H\033[2JRafter-clear")
    check()
    if resize:
        screen.resize(8, 12)
    else:
        feed("\r\n" + "Rrow\r\n" * 60)
    for offset in range(screen.historybuf.count + 1):
        screen.scroll_to_absolute(offset)
        check()

# A blank or repeated history tip must not match empty rows below the cursor.
for local in ("\r\n" * 5, "\r\nlocal\r\n", "local\r\n\r\n", "same\r\nlocal\r\n"):
    screen = Screen(None, 8, 26, 40)
    session = SessionRows()
    feed(local * 10 + start + "Rfirst")
    check()
    feed("\033[H\033[2JRafter-clear")
    check()
    screen.resize(8, 12)
    check()

# Two identical SSH commands. The clear and a burst share one refresh.
screen = Screen(None, 8, 26, 40)
session = SessionRows()
feed("ssh a\r\n" + start + "old\r\n" + "local\r\n" * 12 + "ssh a\r\n" + start + "Rnew")
check()
feed("\033[H\033[2J" + "Rrow\r\n" * 20)
for offset in range(screen.historybuf.count + 1):
    screen.scroll_to_absolute(offset)
    check()

# At capacity a blank history tip can replace a different blank history tip.
screen = Screen(None, 8, 26, 40)
session = SessionRows()
feed("local\r\n" * 40 + "\r\n" + "local\r\n" * 6 + "ssh a\r\n" + start + "Rfirst")
check()
feed("\r\n" * 9 + "Rlast")
for offset in range(screen.historybuf.count + 1):
    screen.scroll_to_absolute(offset)
    check()

# A dotfiles prompt already contains its own host label.
screen = Screen(None, 6, 70, 40)
session = SessionRows()
feed(start + "🏘️ [build] [amy@~] ➔ echo ok\r\nResult\r\n🌐 [prod] [amy@~] ➔ ")
check()

# The foreground job owns the label, even across suspend, a second SSH and fg.
event = watcher["on_set_user_var"]
window = SimpleNamespace(id=1, user_vars={}, child=SimpleNamespace(child_fd=5))
groups = SimpleNamespace(tcgetpgrp=lambda fd: group, getpgid=lambda pid: pid)


def fake_dock(boss, owner, host, resumed):
    return SimpleNamespace(id=2, host=host, resumed=resumed, restore_padding=lambda: None, refresh=lambda: None)


def label(value):
    event(boss, window, {"key": "jm_ssh_dock", "value": value})


boss = SimpleNamespace(mark_window_for_close=lambda _id: None)
with patch.dict(event.__globals__, os=groups, SSHDock=fake_dock,
                add_timer=lambda *_: 1, remove_timer=lambda _id: None):
    group = 10
    label("alpha")
    state = watcher["sessions"][1]
    group = 20
    label("beta")
    if state.dock.host != "beta":
        raise AssertionError("second label ignored")
    label("")
    group = 1
    state.refresh(None)
    if state.dock is not None:
        raise AssertionError("local prompt labeled")
    group = 10
    state.refresh(None)
    if state.dock.host != "alpha" or not state.dock.resumed:
        raise AssertionError("wrong resumed host")
    label(None)
    if watcher["sessions"]:
        raise AssertionError("session retained after exit")

print("Kitty SSH dock row tests passed.")
