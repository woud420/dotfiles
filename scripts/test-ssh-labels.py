"""Test argument forwarding, label selection and trap cleanup without SSH or a GUI."""

import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]

shells = [["/bin/bash", "--noprofile", "--norc", "-ic"]]
if zsh := shutil.which("zsh"):
    shells.append([zsh, "-fic"])
for bash in ("/opt/homebrew/bin/bash", "/usr/local/bin/bash"):
    if Path(bash).is_file():
        shells.append([bash, "--noprofile", "--norc", "-ic"])
apps = ("rex", "ghostty") if sys.platform == "darwin" else ("rex",)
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

# Exercise the real traps in a PTY, stubbing just title changes and ssh.
probe = r'''
source "$1" || exit 1
_ssh_title() { echo "$_ssh_label_target:$#:$1:$2" >> "$LOG"; echo "old title"; }
trap 'echo outer >> "$LOG"' EXIT
ssh other uptime
ssh piped </dev/null
ssh -J relay ada@staging
'''
with tempfile.TemporaryDirectory() as directory:
    fake = Path(directory) / "ssh"
    fake.write_text('#!/bin/sh\necho "ssh:$*" >> "$LOG"\nexit 42\n')
    fake.chmod(0o755)
    log = Path(directory) / "calls"
    for shell in shells:
        for app in apps:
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
            expected = ["ssh:other uptime", "ssh:piped", f"{app}:1:🏘️ [staging]:",
                        "ssh:-J relay ada@staging", f"{app}:2:🏘️ [staging]:old title", "outer"]
            if result.returncode != 42 or log.read_text().splitlines() != expected:
                raise AssertionError((shell, app, result.returncode, log.read_text()))
print("SSH argument and title tests passed.")
