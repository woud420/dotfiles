"""Exercise the SSH dock with Kitty's terminal parser without a GUI or network."""

import runpy
from pathlib import Path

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

# A dotfiles prompt already contains its own host label.
screen = Screen(None, 6, 70, 40)
session = SessionRows()
feed(start + "🏘️ [build] [amy@~] ➔ echo ok\r\nResult\r\n🌐 [prod] [amy@~] ➔ ")
check()
print("Kitty SSH dock row tests passed.")
