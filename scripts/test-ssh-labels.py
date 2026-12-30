"""Test argument forwarding, label selection and trap cleanup without SSH or a GUI."""

import errno
import fcntl
import os
import select
import shutil
import subprocess
import sys
import tempfile
import termios
from pathlib import Path

root = Path(__file__).resolve().parents[1]

shells = [["/bin/bash", "--noprofile", "--norc", "-ic"]]
if zsh := shutil.which("zsh"):
    shells.append([zsh, "-fic"])
for bash in ("/opt/homebrew/bin/bash", "/usr/local/bin/bash"):
    if Path(bash).is_file():
        shells.append([bash, "--noprofile", "--norc", "-ic"])
apps = ("rex", "kitty", "ghostty") if sys.platform == "darwin" else ("rex", "kitty")
hook = sys.argv[1] if len(sys.argv) > 1 else str(root / "common/shell-functions/ssh.sh")
env = dict(os.environ, TERM_PROGRAM="", REX_BLOCK="", TERM="xterm-kitty", KITTY_WINDOW_ID="1", JM_KITTY_DOCK="1", SSH_CONNECTION="")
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

def read_pty(master, timeout):
    """Drain queued bytes until the slave closes or stops producing output."""
    data = bytearray()
    while select.select([master], [], [], timeout)[0]:
        try:
            chunk = os.read(master, 8192)
        except OSError as error:
            if error.errno != errno.EIO:  # Linux signals a closed PTY with EIO.
                raise
            break
        if not chunk:
            break
        data.extend(chunk)
    return bytes(data)


# Exercise the real traps, Kitty sequences and Rex invocation without a GUI.
probe = r'''
source "$1" || exit 1
if [[ $_ssh_label_target == ghostty ]]; then
    _ssh_title() { echo "ghostty:$#:$1:$2" >> "$LOG"; echo "old title"; }
fi
trap 'echo outer >> "$LOG"' EXIT
ssh other uptime
ssh piped </dev/null
ssh -J relay ada@staging
'''
with tempfile.TemporaryDirectory() as directory:
    fake = Path(directory) / "ssh"
    fake.write_text('#!/bin/sh\necho "ssh:$*" >> "$LOG"\nexit 42\n')
    fake.chmod(0o755)
    rex = Path(directory) / "rex"
    rex.write_text('#!/bin/sh\necho "rex:$*" >> "$LOG"\necho "007"\n')
    rex.chmod(0o755)
    log = Path(directory) / "calls"
    for shell in shells:
        for app in apps:
            test_env = dict(env, TERM_PROGRAM=app, HOME=directory,
                            REX_BLOCK="block:test" if app == "rex" else "", LOG=str(log), PATH=directory)
            log.write_text("")
            master, slave = os.openpty()
            try:
                result = subprocess.run(
                    [*shell, probe, "test", hook],
                    env=test_env, stdin=slave, stdout=slave, stderr=slave, timeout=5, check=False)
                output = read_pty(master, 0.1) if app == "kitty" else b""
            finally:
                os.close(slave)
                os.close(master)
            expected = ["ssh:other uptime", "ssh:piped", "ssh:-J relay ada@staging", "outer"]
            if app == "rex":
                call = (f"rex:--autostart=false --timeout 2s do -b block:test {directory}/"
                        ".config/shell-functions/ssh/rex.lua id=block:test title=🏘️ [staging]")
                expected.insert(2, call)
                expected.insert(-1, call + " previous=:007")
            elif app == "ghostty":
                expected.insert(2, "ghostty:1:🏘️ [staging]:")
                expected.insert(-1, "ghostty:2:🏘️ [staging]:old title")
            else:
                start = b"\033]133;C\007\033]1337;SetUserVar=jm_ssh_dock=c3RhZ2luZw==\007"
                stop = b"\033]133;D\007\033]1337;SetUserVar=jm_ssh_dock\007"
                if start + stop not in output or output.count(b"jm_ssh_dock") != 2:
                    raise AssertionError((shell, output))
            if result.returncode != 42 or log.read_text().splitlines() != expected:
                raise AssertionError((shell, app, result.returncode, log.read_text()))
    # A controlling terminal is required for the job-specific stop sent by
    # OpenSSH's suspend escape. The prompt must regain control before fg.
    def controlling_tty():
        os.setsid()
        fcntl.ioctl(0, termios.TIOCSCTTY, 0)

    fake.write_text('''#!/bin/sh
[ "$1" = worker ] || echo "$1" >> "$LOG"
case "$1" in
    alpha|beta|other|retry|custom)
        kill -TSTP "$$"
        echo "resumed $1" >> "$LOG"
        if [ "$1" = alpha ] || [ "$1" = custom ]; then exit 42; fi
        if [ "$1" = beta ]; then
            kill -TSTP "$$"
            echo "resumed again" >> "$LOG"
        fi
        ;;
    worker)
        # Become the current job while a different SSH login fails.
        for i in 1 2 3 4 5 6 7 8 9 10; do
            [ ! -e "$LOG.pause" ] || break
            /bin/sleep 0.05
        done
        kill -TSTP "$$"
        echo "resumed worker" >> "$LOG"
        ;;
    failed)
        if [ -n "$TEST_PROMOTION" ]; then
            : > "$LOG.pause"
            /bin/sleep 0.1
        fi
        exit 255
        ;;
esac
''')
    rex.write_text('''#!/bin/sh
case "$*" in
    *"[retry]")
        if [ ! -e "$LOG.attempt" ]; then
            : > "$LOG.attempt"
            exit 1
        fi
        echo retrying >> "$LOG"
        ;;
    *previous=:) echo restored >> "$LOG" ;;
    *) args="$*"; echo "${args##*title=}" >> "$LOG" ;;
esac
''')
    # Zsh can report zero for a resumed shell function. Compare with builtin fg.
    commands = b'''fg() { echo custom-fg >> "$LOG"; builtin fg "$@"; }
source "$HOOK"
ssh custom
echo "tracked ${#_ssh_job_hosts[@]}" >> "$LOG"
fg
native_status=$?
unset -f fg
source "$HOOK"
ssh alpha
ssh failed
ssh beta
fg %1
resumed_status=$?
[[ $resumed_status == "$native_status" ]] || echo "status mismatch $resumed_status $native_status" >> "$LOG"
fg
fg
command ssh other
fg
ssh retry
fg
if [[ -n $BASH_VERSION ]]; then
    command ssh worker &
    export TEST_PROMOTION=yes
    command ssh other
    ssh failed
    fg %1
    fg %2
fi
exit 0
'''
    for shell in shells:
        log.write_text("")
        for flag in ("attempt", "pause"):
            Path(f"{log}.{flag}").unlink(missing_ok=True)
        master, slave = os.openpty()
        interactive = [*shell[:-1], shell[-1][:-1]]
        with subprocess.Popen(
            interactive, stdin=slave, stdout=slave, stderr=slave,
            env=dict(env, PATH=directory, HOME=directory, REX_BLOCK="block:test",
                     LOG=str(log), TEST_PROMOTION="", HOOK=hook, HISTFILE="/dev/null"),
            preexec_fn=controlling_tty,
        ) as proc:
            os.close(slave)
            try:
                os.write(master, commands)
                read_pty(master, 5)
            finally:
                os.close(master)
            proc.wait(timeout=2)
        expected = [
            "🏘️ [custom]", "custom", "restored", "tracked 0", "custom-fg", "resumed custom",
            "🏘️ [alpha]", "alpha", "restored",
            "🏘️ [failed]", "failed", "restored",
            "🏘️ [beta]", "beta", "restored",
            "🏘️ [alpha]", "resumed alpha", "restored",
            "🏘️ [beta]", "resumed beta", "restored",
            "🏘️ [beta]", "resumed again", "restored",
            "other", "resumed other",
            "retry", "retrying", "resumed retry", "restored",
        ]
        if shell[0].endswith("bash"):
            expected.extend(["other", "🏘️ [failed]", "failed", "restored", "resumed worker", "resumed other"])
        if proc.returncode or log.read_text().splitlines() != expected:
            raise AssertionError((shell, proc.returncode, log.read_text()))
print("SSH argument and title tests passed.")
