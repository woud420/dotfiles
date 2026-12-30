#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-install-test.XXXXXX")"
TEST_HOME="$TMP_DIR/home"
DRY_HOME="$TMP_DIR/dry-home"
STUB_DIR="$TMP_DIR/bin"
STUB_LOG="$TMP_DIR/stubs.log"
INSTALL_BACKUP="$TMP_DIR/install-backup"
MANUAL_BACKUP="$TMP_DIR/manual-backup"

cleanup() {
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

mkdir -p \
    "$TEST_HOME/.mozilla/firefox/test.default/chrome" \
    "$TEST_HOME/.ssh" \
    "$TEST_HOME/etc/pacman.d" \
    "$DRY_HOME" \
    "$STUB_DIR"

printf 'pre-install bashrc\n' > "$TEST_HOME/.bashrc"
# Stands in for /etc on Arch: the Rex step adds its repository here
printf '[options]\n' > "$TEST_HOME/etc/pacman.conf"
printf 'stale vimrc\n' > "$TEST_HOME/.vimrc"
# What git-ai's install-hooks leaves in ~/.gitconfig
TRACE2_TARGET="af_unix:stream:$TEST_HOME/.git-ai/internal/daemon/trace2.sock"
printf '[user]\n\tname = Pre Install\n[trace2]\n\teventTarget = %s\n\teventNesting = 0\n' \
    "$TRACE2_TARGET" > "$TEST_HOME/.gitconfig"
cat > "$TEST_HOME/.ssh/config" <<'SSH_CONFIG'
Host github.com
  User git
  IdentityFile ~/.ssh/github_ed25519
SSH_CONFIG
cat > "$TEST_HOME/.mozilla/firefox/profiles.ini" <<'PROFILE'
[InstallTest]
Default=test.default
Locked=1

[Profile0]
Name=default
IsRelative=1
Path=test.default
Default=1
PROFILE

cat > "$STUB_DIR/vim" <<'STUB'
#!/usr/bin/env bash
printf 'vim %s\n' "$*" >> "${DOTFILES_INSTALL_TEST_LOG:?}"
exit 0
STUB

cat > "$STUB_DIR/nvim" <<'STUB'
#!/usr/bin/env bash
printf 'nvim %s\n' "$*" >> "${DOTFILES_INSTALL_TEST_LOG:?}"
exit 0
STUB

# A temporary HOME does not isolate the launchd/systemd session or networking.
for command_name in launchctl systemctl; do
    cat > "$STUB_DIR/$command_name" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
done
# Rex and lingering are stubbed: the real ones change this account's services
cat > "$STUB_DIR/rex" <<'STUB'
#!/usr/bin/env bash
printf 'rex %s\n' "$*" >> "${DOTFILES_INSTALL_TEST_LOG:?}"
exit 0
STUB
cat > "$STUB_DIR/loginctl" <<'STUB'
#!/usr/bin/env bash
printf 'no\n'
STUB
cat > "$STUB_DIR/curl" <<'STUB'
#!/usr/bin/env bash
exit 1
STUB

# Assistants and rtk are stubbed so the result doesn't depend on the host
for command_name in codex claude gemini fzf; do
    cat > "$STUB_DIR/$command_name" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
done
# Claude's native installer uses ~/.local/bin; the installer must find it there
mkdir -p "$TEST_HOME/.local/bin"
mv "$STUB_DIR/claude" "$TEST_HOME/.local/bin/claude"
cat > "$STUB_DIR/rtk" <<'STUB'
#!/usr/bin/env bash
printf 'rtk %s\n' "$*" >> "${DOTFILES_INSTALL_TEST_LOG:?}"
case "$*" in
    'gain --help') printf 'Usage: rtk gain [OPTIONS]\n' ;;
    'init --show'*) printf '[ok] Global hook: stub\n' ;;
esac
exit 0
STUB

chmod +x "$STUB_DIR/"*

fail() {
    printf 'FAIL: %s\n' "$1" >&2
    exit 1
}

assert_regular_copy() {
    local path="$1"
    local expected_source="$2"
    [[ -f "$path" ]] || fail "$path is not a regular file"
    [[ ! -L "$path" ]] || fail "$path must not be a symlink"
    cmp -s "$path" "$expected_source" || fail "$path differs from $expected_source"
}

assert_file() {
    local path="$1"
    [[ -f "$path" ]] || fail "$path is not a file"
}

run_installer() {
    local home="$1"
    local backup_dir="$2"
    shift 2

    HOME="$home" \
    CODEX_HOME="$home/.codex" \
    CLAUDE_CONFIG_DIR="$home/claude profile" \
    PATH="$STUB_DIR:$PATH" \
    KITTY_PID='' \
    DOTFILES_SKIP_PRIVATE_SKILLS="${DOTFILES_SKIP_PRIVATE_SKILLS:-1}" \
    DOTFILES_INSTALL_TEST_LOG="$STUB_LOG" \
    DOTFILES_BACKUP_DIR="$backup_dir" \
    DOTFILES_FULL_INSTALL=1 \
    DOTFILES_SSHD_KEX_DROPIN="$home/sshd-pq-kex.conf" \
    DOTFILES_REX_PACMAN_ETC="$home/etc" \
    XDG_RUNTIME_DIR="$TMP_DIR/run" \
    DOTFILES_SWAY_WRAPPER="$home/sway-wrapper" \
        "$ROOT_DIR/install.sh" "$@"
}

mkdir -p "$TEST_HOME/claude profile"
printf '%s\n' '{"hooks":{"SessionEnd":[{"hooks":[{"type":"command","command":"true"}]}]}}' > "$TMP_DIR/claude-original.json"
cp "$TMP_DIR/claude-original.json" "$TEST_HOME/claude profile/settings.json"
run_installer "$TEST_HOME" "$INSTALL_BACKUP" --no-packages > "$TMP_DIR/install.log"

if ! command -v agy >/dev/null && ! command -v antigravity >/dev/null &&
    [[ "$OSTYPE" != darwin* || ! -d /Applications/Antigravity.app ]]; then
    [[ ! -e "$TEST_HOME/.gemini/config/skills.json" ]] || fail "Gemini CLI alone must not install the Antigravity manifest"
fi

assert_regular_copy "$TEST_HOME/.bashrc" "$ROOT_DIR/common/shell/.bashrc"
assert_regular_copy "$TEST_HOME/.zshrc" "$ROOT_DIR/common/shell/.zshrc"
assert_regular_copy "$TEST_HOME/.gitconfig" "$ROOT_DIR/common/git/.gitconfig"
trace2_file="$TEST_HOME/.config/git/trace2.gitconfig"
[[ "$(git config --file "$trace2_file" trace2.eventTarget)" == "$TRACE2_TARGET" ]] ||
    fail "trace2.eventTarget was not moved to $trace2_file"
[[ "$(git config --file "$trace2_file" trace2.eventNesting)" == "0" ]] ||
    fail "trace2.eventNesting was not moved to $trace2_file"
[[ "$(HOME="$TEST_HOME" GIT_CONFIG_NOSYSTEM=1 git config --global --includes trace2.eventTarget)" == "$TRACE2_TARGET" ]] ||
    fail "the installed ~/.gitconfig does not include $trace2_file"
assert_regular_copy "$TEST_HOME/.vim/vimrc" "$ROOT_DIR/.vim/vimrc"
[[ ! -e "$TEST_HOME/.vimrc" ]] || fail "stale ~/.vimrc was not retired (it shadows ~/.vim/vimrc)"
assert_regular_copy "$TEST_HOME/.config/nvim/init.vim" "$ROOT_DIR/common/nvim/init.vim"
assert_regular_copy "$TEST_HOME/.config/nvim/coc-settings.json" "$ROOT_DIR/.vim/coc-settings.json"

assert_file "$TEST_HOME/.gnu_aliases"
assert_file "$TEST_HOME/.dircolors"
assert_file "$TEST_HOME/.config/kitty/kitty.conf"
if [[ "$OSTYPE" == darwin* ]]; then
    grep -Fxq 'cask "rex-app"' "$ROOT_DIR/darwin/Brewfile" || fail "Superlogical Rex cask missing"
    if grep -Eq '^brew "rex"([, ]|$)' "$ROOT_DIR/darwin/Brewfile"; then
        fail "Rexify conflicts with the Superlogical Rex CLI"
    fi
    assert_regular_copy "$TEST_HOME/.config/shell-functions/ssh/ghostty.applescript" "$ROOT_DIR/common/shell-functions/ssh/ghostty.applescript"
    assert_regular_copy "$TEST_HOME/.config/kitty/ssh_dock.py" "$ROOT_DIR/darwin/ssh_dock.py"
else
    [[ ! -e "$TEST_HOME/.config/shell-functions/ssh/ghostty.applescript" ]] || fail "Ghostty AppleScript installed on Linux"
    [[ ! -e "$TEST_HOME/.config/kitty/ssh_dock.py" ]] || fail "macOS SSH dock installed on Linux"
fi
assert_regular_copy "$TEST_HOME/.config/shell-functions/ssh/rex.lua" "$ROOT_DIR/common/shell-functions/ssh/rex.lua"
assert_regular_copy "$TEST_HOME/.config/shell-functions/ssh.sh" "$ROOT_DIR/common/shell-functions/ssh.sh"
python3 "$ROOT_DIR/scripts/test-ssh-labels.py" "$TEST_HOME/.config/shell-functions/ssh.sh"
assert_file "$TEST_HOME/.config/shell-functions/git.sh"
assert_regular_copy "$TEST_HOME/.config/shell-functions/editor.sh" "$ROOT_DIR/common/shell-functions/editor.sh"
assert_regular_copy "$TEST_HOME/.config/shell-functions/which.sh" "$ROOT_DIR/common/shell-functions/which.sh"
assert_file "$TEST_HOME/.local/bin/sudo-askpass"
expected_askpass="$TEST_HOME/.local/bin/sudo-askpass"
[[ "$OSTYPE" != darwin* ]] || expected_askpass=""
for test_shell in bash zsh; do
    command -v "$test_shell" >/dev/null 2>&1 || continue
    # shellcheck disable=SC2016
    actual_askpass="$(env -u SUDO_ASKPASS HOME="$TEST_HOME" "$test_shell" -c \
        '. "$HOME/.config/shell-functions/sudo.sh"; printf "%s" "${SUDO_ASKPASS:-}"')"
    [[ "$actual_askpass" == "$expected_askpass" ]] ||
        fail "$test_shell: SUDO_ASKPASS is '$actual_askpass', expected '$expected_askpass'"
done
managed_ssh="$TEST_HOME/.ssh/config.dotfiles"
common_ssh="$ROOT_DIR/common/ssh/config"
if [[ "$OSTYPE" == darwin* ]] &&
    /usr/bin/ssh -Q kex | grep -Fx 'mlkem768x25519-sha256' >/dev/null &&
    ssh -Q kex | grep -Fx 'mlkem768x25519-sha256' >/dev/null; then
    cat "$ROOT_DIR/darwin/ssh/kex.conf" "$common_ssh" > "$TMP_DIR/expected-ssh"
    assert_regular_copy "$managed_ssh" "$TMP_DIR/expected-ssh"
    # Reproduce macOS's system preference after loading the user's config.
    cat > "$TMP_DIR/ssh-client.conf" <<EOF
Include "$managed_ssh"
Host *
  KexAlgorithms ^ecdh-sha2-nistp256
EOF
    kex="$(ssh -G -F "$TMP_DIR/ssh-client.conf" example.invalid 2>/dev/null | awk '$1 == "kexalgorithms" { print $2 }')"
    [[ "$kex" == mlkem768x25519-sha256,* ]] || fail "ML-KEM must be the first SSH key exchange"
    [[ ",$kex," == *,curve25519-sha256,* ]] || fail "SSH must retain a classical fallback"
else
    assert_regular_copy "$managed_ssh" "$common_ssh"
fi
grep -q 'Include ~/.ssh/config.dotfiles' "$TEST_HOME/.ssh/config" || fail "shared SSH include is missing"
grep -q 'IdentityFile ~/.ssh/github_ed25519' "$TEST_HOME/.ssh/config" || fail "machine-local SSH identity was lost"
! grep -Eq '^[[:space:]]*IdentityFile[[:space:]]' "$TEST_HOME/.ssh/config.dotfiles" \
    || fail "shared SSH config must not select a machine-specific identity"

assert_regular_copy "$TEST_HOME/.local/bin/vim-plug-update" "$ROOT_DIR/scripts/vim-plug-update.sh"
if [[ "$OSTYPE" != darwin* ]] && command -v systemctl >/dev/null 2>&1; then
    assert_regular_copy "$TEST_HOME/.config/systemd/user/vim-plug-update.service" \
        "$ROOT_DIR/linux/common/systemd/vim-plug-update.service"
    assert_regular_copy "$TEST_HOME/.config/systemd/user/vim-plug-update.timer" \
        "$ROOT_DIR/linux/common/systemd/vim-plug-update.timer"
    [[ -L "$TEST_HOME/.config/systemd/user/timers.target.wants/vim-plug-update.timer" ]] \
        || fail "vim-plug-update.timer is not enabled via wants symlink"
fi

if [[ "${DOTFILES_SKIP_PRIVATE_SKILLS:-1}" == "0" ]]; then
    assert_regular_copy "$TEST_HOME/.agents/skills/autoresearch/SKILL.md" \
        "$ROOT_DIR/private/skills/autoresearch/SKILL.md"
    assert_regular_copy "$TEST_HOME/.agents/skills/skillpack-sync/SKILL.md" \
        "$ROOT_DIR/private/skills/skillpack-sync/SKILL.md"
    for skill in session-review skill-improve; do
        assert_regular_copy "$TEST_HOME/claude profile/skills/$skill/SKILL.md" \
            "$ROOT_DIR/private/skills/$skill/SKILL.md"
    done
    [[ ! -e "$TEST_HOME/.agents/skills/archive-triage" ]] \
        || fail "candidate private skill was installed"
fi

for agent_file in "$TEST_HOME/.codex/AGENTS.md" "$TEST_HOME/.claude/CLAUDE.md"; do
    assert_file "$agent_file"
    grep -q '^# Agent Context$' "$agent_file" || fail "$agent_file is missing the shared instructions"
    grep -q '^# Machine: ' "$agent_file" || fail "$agent_file is missing the machine notes"
done
[[ "$(head -1 "$TEST_HOME/.codex/AGENTS.md")" == "@$TEST_HOME/.codex/RTK.md" ]] \
    || fail "Codex instructions do not start with the rtk reference"
[[ "$(head -1 "$TEST_HOME/.claude/CLAUDE.md")" == "@RTK.md" ]] \
    || fail "Claude instructions do not start with the rtk reference"
[[ ! -e "$TEST_HOME/AGENTS.md" && ! -e "$TEST_HOME/MACHINE.md" ]] \
    || fail "agent context must not be written to the home folder"
grep -q '^rtk init -g --codex ' "$STUB_LOG" || fail "rtk was not set up for Codex"
grep -q '^rtk init -g --auto-patch ' "$STUB_LOG" || fail "rtk was not set up for Claude Code"

# Inspect what the full installer restored, including the optional private hook.
python3 - "$TEST_HOME" "${DOTFILES_SKIP_PRIVATE_SKILLS:-1}" <<'PYTEST'
import json
import shlex
import sys
from pathlib import Path

home = Path(sys.argv[1])
path = home / ".codex/hooks.json"
config = json.loads(path.read_text())
handlers = [(event, group.get("matcher"), hook) for event, groups in config["hooks"].items()
            for group in groups for hook in group["hooks"]]
git_ai = str(home / ".git-ai/bin/git-ai")
expected = {
    ("PreToolUse", "RTK · Route shell commands", "Bash"),
    ("SessionStart", "Code graph · Check status at startup", "startup|resume"),
    ("PostToolUse", "Code graph · Update after edits and commands", "Write|Edit|Bash"),
    ("PreToolUse", "Git AI · Snapshot files before edits and shell commands", None),
    ("PostToolUse", "Git AI · Record attribution after edits and shell commands", None),
    ("Stop", "Git AI · Run checkpoint command at turn end", None),
}
if sys.argv[2] == "0":
    expected.add(("SessionEnd", "Session review · Save local report", None))
assert {(e, h["statusMessage"], m) for e, m, h in handlers} == expected
assert len(handlers) == len(expected)
for event, _, handler in handlers:
    command = shlex.split(handler["command"])
    if handler["statusMessage"].startswith("Git AI"):
        assert command == [git_ai, "checkpoint", "codex", "--hook-input", "stdin"]
    if event == "SessionEnd":
        assert command[1:] == [str(home / ".agents/skills/session-review/scripts/end_review.py"), "codex"]
        assert Path(command[1]).is_file()

claude = home / "claude profile"
groups = json.loads((claude / "settings.json").read_text())["hooks"]["SessionEnd"]
commands = [shlex.split(h["command"]) for group in groups for h in group["hooks"]]
assert commands[0] == ["true"]
if sys.argv[2] == "0":
    assert len(commands) == 2
    worker = claude / "skills/session-review/scripts/end_review.py"
    assert commands[1][1:] == [str(worker), "claude"] and worker.is_file()
else:
    assert len(commands) == 1

prefs = home / ".git-ai/config.json"
settings = json.loads(prefs.read_text())
assert settings["codex_hooks_format"] == "hooks_json"
settings["allowed_repositories"] = ["/example"]
prefs.write_text(json.dumps(settings))
config["hooks"]["Stop"].append({"hooks": [{"type": "command", "command": "true"}]})
path.write_text(json.dumps(config))
PYTEST

if [[ "${DOTFILES_SKIP_PRIVATE_SKILLS:-1}" == "0" ]]; then
    cmp "$TMP_DIR/claude-original.json" "$INSTALL_BACKUP/files/claude profile/settings.json"
fi
cp "$TEST_HOME/claude profile/settings.json" "$TMP_DIR/claude-before-reinstall.json"
cp "$TEST_HOME/.codex/hooks.json" "$TMP_DIR/hooks-before-reinstall.json"
cp "$TEST_HOME/.git-ai/config.json" "$TMP_DIR/git-ai-before-reinstall.json"
cp "$STUB_DIR/gemini" "$TEST_HOME/.local/bin/agy"
run_installer "$TEST_HOME" "$INSTALL_BACKUP" --no-packages > "$TMP_DIR/reinstall.log"
assert_regular_copy "$TEST_HOME/.gemini/config/skills.json" "$ROOT_DIR/common/antigravity/skills.json"
python3 - "$TEST_HOME" <<'PYTEST'
import json
import sys
from pathlib import Path

home = Path(sys.argv[1])
manifest = home / ".gemini/config/skills.json"
targets = [(manifest.parent / entry["path"]).resolve()
           for entry in json.loads(manifest.read_text())["entries"]]
assert targets == [(home / ".agents/skills").resolve()]
PYTEST

cmp "$TEST_HOME/claude profile/settings.json" "$TMP_DIR/claude-before-reinstall.json"
cmp "$TEST_HOME/.codex/hooks.json" "$TMP_DIR/hooks-before-reinstall.json"
cmp "$TEST_HOME/.git-ai/config.json" "$TMP_DIR/git-ai-before-reinstall.json"

AUDIT_LOG="$INSTALL_BACKUP/install-audit.tsv"
[[ -f "$AUDIT_LOG" ]] || fail "audit log was not created"
grep -q $'\tcopy\t' "$AUDIT_LOG" || fail "audit log has no copy action"
! grep -q $'\tlink\t' "$AUDIT_LOG" || fail "audit log must not contain link actions"
grep -q "$ROOT_DIR/common/nvim/init.vim" "$AUDIT_LOG" || fail "audit log does not include neovim init"
grep -q '^pre-install bashrc$' "$INSTALL_BACKUP/files/.bashrc" || fail "pre-install bashrc was not backed up"
grep -q '^stale vimrc$' "$INSTALL_BACKUP/files/.vimrc" || fail "stale ~/.vimrc was not backed up before removal"
grep -q 'IdentityFile ~/.ssh/github_ed25519' "$INSTALL_BACKUP/files/.ssh/config" \
    || fail "machine-local SSH config was not backed up"

os_id=""
if [[ -f /etc/os-release ]]; then
    # shellcheck disable=SC1091
    source /etc/os-release
    os_id="${ID,,}"
fi
if [[ "$os_id" == "arch" ]]; then
    assert_regular_copy "$TEST_HOME/.mozilla/firefox/test.default/user.js" "$ROOT_DIR/linux/arch/firefox/user.js"
    assert_regular_copy "$TEST_HOME/.mozilla/firefox/test.default/chrome/userChrome.css" "$ROOT_DIR/linux/arch/firefox/chrome/userChrome.css"
    assert_regular_copy "$TEST_HOME/.mozilla/firefox/test.default/chrome/userContent.css" "$ROOT_DIR/linux/arch/firefox/chrome/userContent.css"
    assert_regular_copy "$TEST_HOME/.vim/settings/theme-overlay.vim" "$ROOT_DIR/linux/arch/.vim/settings/theme-overlay.vim"
    if command -v sshd >/dev/null 2>&1 && ssh -Q kex 2>/dev/null | grep -qx 'mlkem768x25519-sha256'; then
        assert_regular_copy "$TEST_HOME/sshd-pq-kex.conf" "$ROOT_DIR/linux/arch/sshd/05-pq-kex.conf"
    fi
    assert_regular_copy "$TEST_HOME/etc/pacman.d/rex.conf" "$ROOT_DIR/linux/arch/rex/rex.conf"
    [[ "$(grep -cxF "Include = $TEST_HOME/etc/pacman.d/rex.conf" "$TEST_HOME/etc/pacman.conf")" == 1 ]] \
        || fail "pacman.conf does not include the Rex repository exactly once"
    grep -qx 'rex server install' "$STUB_LOG" || fail "the Rex server was not enabled"
    assert_regular_copy "$TEST_HOME/sway-wrapper" "$ROOT_DIR/linux/arch/bin/sway"
    [[ -x "$TEST_HOME/sway-wrapper" ]] || fail "sway wrapper is not executable"
    run_installer "$TEST_HOME" "$INSTALL_BACKUP" --no-packages > "$TMP_DIR/reinstall.log"
    [[ "$(grep -cxF "Include = $TEST_HOME/etc/pacman.d/rex.conf" "$TEST_HOME/etc/pacman.conf")" == 1 ]] \
        || fail "a second install added the Rex repository to pacman.conf again"
elif [[ "$(uname -s)" == "Darwin" ]]; then
    assert_regular_copy "$TEST_HOME/.vim/settings/theme-overlay.vim" "$ROOT_DIR/darwin/.vim/settings/theme-overlay.vim"
else
    [[ ! -e "$TEST_HOME/.vim/settings/theme-overlay.vim" ]] \
        || fail "a Vim theme overlay was installed on a platform without one"
fi
if [[ "$os_id" != "arch" ]]; then
    [[ ! -e "$TEST_HOME/sshd-pq-kex.conf" ]] || fail "the sshd key exchange drop-in was installed outside Arch"
    [[ ! -e "$TEST_HOME/etc/pacman.d/rex.conf" ]] || fail "the Rex repository was installed outside Arch"
    ! grep -q '^rex ' "$STUB_LOG" || fail "the Rex server was enabled outside Arch"
fi

if ! run_installer "$TEST_HOME" "$INSTALL_BACKUP" --check > "$TMP_DIR/check-clean.log" 2>&1; then
    cat "$TMP_DIR/check-clean.log" >&2
    fail "--check rejected a clean install"
fi

printf 'locally changed zshrc\n' > "$TEST_HOME/.zshrc"
if run_installer "$TEST_HOME" "$INSTALL_BACKUP" --check > "$TMP_DIR/check-drift.log" 2>&1; then
    fail "--check did not detect a changed zshrc"
fi

run_installer "$TEST_HOME" "$MANUAL_BACKUP" --backup-only > "$TMP_DIR/backup.log"
grep -q '^locally changed zshrc$' "$MANUAL_BACKUP/files/.zshrc" || fail "--backup-only did not preserve live drift"
grep -q '^locally changed zshrc$' "$TEST_HOME/.zshrc" || fail "--backup-only changed the live file"

cp "$ROOT_DIR/common/shell/.zshrc" "$TEST_HOME/.zshrc"
if ! run_installer "$TEST_HOME" "$INSTALL_BACKUP" --check > "$TMP_DIR/check-restored.log" 2>&1; then
    cat "$TMP_DIR/check-restored.log" >&2
    fail "--check rejected the restored install"
fi

run_installer "$DRY_HOME" "$TMP_DIR/dry-backup" --dry-run --no-packages > "$TMP_DIR/dry-run.log"
[[ -z "$(find "$DRY_HOME" -mindepth 1 -print -quit)" ]] || fail "--dry-run changed HOME"

DRY_TRACE2_HOME="$TMP_DIR/dry-trace2-home"
mkdir -p "$DRY_TRACE2_HOME"
printf '[trace2]\n\teventTarget = /tmp/x.sock\n' > "$DRY_TRACE2_HOME/.gitconfig"
run_installer "$DRY_TRACE2_HOME" "$TMP_DIR/dry-trace2-backup" --dry-run --no-packages > "$TMP_DIR/dry-trace2.log"
grep -Fq "Would move trace2 settings" "$TMP_DIR/dry-trace2.log" || fail "--dry-run did not report the trace2 move"
[[ ! -e "$DRY_TRACE2_HOME/.config/git/trace2.gitconfig" ]] || fail "--dry-run wrote the trace2 file"
[[ ! -e "$TMP_DIR/dry-backup" ]] || fail "--dry-run created a backup directory"
! grep -Fxq 'rtk gain' "$STUB_LOG" || fail "installer opened RTK usage history to detect the CLI"

# vim step defers to nvim when nvim exists (stubbed here), so no vim invocation
! grep -q '^vim ' "$STUB_LOG" || fail "vim should not be invoked when nvim is present"
grep -q '^nvim --headless -c PlugInstall --sync -c %print -c qa!$' "$STUB_LOG" || fail "nvim plugin install was not invoked"

printf 'Installer test passed.\n'
