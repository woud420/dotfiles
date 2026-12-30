"""Restore the shared Codex hooks and Git AI's hook-install format."""
import argparse
import json
import os
from pathlib import Path
import shlex
import tempfile


def ensure_command_hook(groups, matcher, command):
    matching = [group for group in groups if group.get("matcher") == matcher]
    for group in matching:
        for hook in group["hooks"]:
            if hook.get("command") == command and hook.get("type") == "command":
                return hook

    # Search every matching group before adding a command to the first one.
    if matching:
        group = matching[0]
    else:
        group = {"hooks": []}
        if matcher is not None:
            group["matcher"] = matcher
        groups.append(group)
    hook = {"type": "command", "command": command}
    group["hooks"].append(hook)
    return hook


def configure_hooks(config):
    events = config.setdefault("hooks", {})
    checkpoint = shlex.join([str(Path.home() / ".git-ai/bin/git-ai"),
                             "checkpoint", "codex", "--hook-input", "stdin"])
    in_repo = "cat >/dev/null || true; git rev-parse --git-dir >/dev/null 2>&1 && "
    definitions = [
        ("PreToolUse", "Bash", "rtk hook codex", "RTK · Route shell commands", None),
        ("SessionStart", "startup|resume",
         in_repo + "code-review-graph status || echo 'Not a git repo, skipping'",
         "Code graph · Check status at startup", 10),
        ("PostToolUse", "Write|Edit|Bash", in_repo + "code-review-graph update --skip-flows || true",
         "Code graph · Update after edits and commands", 30),
        ("PreToolUse", None, checkpoint, "Git AI · Snapshot files before edits and shell commands", None),
        ("PostToolUse", None, checkpoint, "Git AI · Record attribution after edits and shell commands", None),
        ("Stop", None, checkpoint, "Git AI · Run checkpoint command at turn end", None),
    ]
    for event, matcher, command, label, timeout in definitions:
        hook = ensure_command_hook(events.setdefault(event, []), matcher, command)
        hook["statusMessage"] = label
        if timeout is not None:
            hook["timeout"] = timeout


def update(path, configure, check):
    if path.is_symlink():
        raise ValueError(f"Expected a regular configuration file at {path}")
    before = path.read_bytes() if path.exists() else None
    config = json.loads(before) if before is not None else {}
    configure(config)
    if before is not None and config == json.loads(before):
        return
    if check:
        raise SystemExit(f"Managed settings differ in {path}")
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", dir=path.parent, delete=False) as out:
        json.dump(config, out, indent=2, ensure_ascii=False)
        out.write("\n")
    try:
        if (path.read_bytes() if path.exists() else None) != before:
            raise RuntimeError(f"Configuration changed during install: {path}")
        os.replace(out.name, path)
    finally:
        Path(out.name).unlink(missing_ok=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    check = parser.parse_args().check
    home = Path.home()
    codex_home = Path(os.environ.get("CODEX_HOME", home / ".codex"))
    update(home / ".git-ai/config.json", lambda c: c.update(codex_hooks_format="hooks_json"), check)
    update(codex_home / "hooks.json", configure_hooks, check)
