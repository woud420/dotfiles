# Private skills

`private/skills` is a Git submodule pinned to a commit in the private
`woud420/skills` repository. The parent repository tracks its SSH URL and commit
ID, not the private contents or credentials.

## Initialize the pinned revision

GitHub SSH access and Python 3 are required to install skills.

```bash
git submodule update --init --checkout -- private/skills
git submodule status -- private/skills
```

If access is unavailable and skills should be skipped explicitly:

```bash
DOTFILES_SKIP_PRIVATE_SKILLS=1 ./install.sh --dry-run
DOTFILES_SKIP_PRIVATE_SKILLS=1 ./install.sh
```

Public CI sets the same variable and never requests private credentials.

## Selection and destinations

| Installation | Selected skills | Destinations |
| --- | --- | --- |
| Full, including `--no-packages` | Manifest `active` and `maintenance` entries | `~/.agents/skills/`, plus `~/.claude/skills/` when `claude` is installed |
| `--preserve-existing` | Active and maintenance; registered candidates already installed at each destination | `~/.agents/skills/`, `~/.claude/skills/` |
| Minimal | Skipped | None |

Only Git-tracked files in selected skill directories are copied. Untracked files
and repository metadata are excluded. Target-only files and unrelated installed
skills remain. Changed managed files are backed up. Invalid manifests, missing
tracked sources, and unsafe destination parents prevent skill copying.

The installer uses the checked-out revision, without fetching a newer remote
commit. Initialize before previewing to see the actual selected file set.

## Update intentionally

Advance the submodule separately from installing into live skill directories:

```bash
git submodule update --remote --checkout -- private/skills
git diff --submodule=log -- private/skills
```

Review the skillpack changes and run its own validation, then run the dotfiles
[repository checks](validation.md). Preview the chosen installation mode before
applying it. Stage `private/skills` only when intentionally recording that new
pin in a parent-repository commit.

Codex reads `~/.agents/skills`, so the installer never writes `~/.codex/skills`;
that folder holds only Codex's own `.system` skills and any Codex-only skills.
A regular `--check` does not check that the pin is the latest remote revision.

## Codex hooks

A full install configures RTK, the code review graph, and Git
AI in `~/.codex/hooks.json` (or `$CODEX_HOME/hooks.json`). The pinned private
session-review skill supplies the seventh hook, which saves a local report at
session end. Git AI's `codex_hooks_format` preference is set to `hooks_json`.
Install RTK, code-review-graph, and Git AI to run their commands. The Git AI
hooks use its standard per-user binary in `~/.git-ai/bin/`.

On a new machine, review and trust the commands in Codex Settings → Hooks or
`/hooks`. Trust decisions and session reports stay local.

## Claude Code hooks

A full install registers the private session-review hook when the `claude` CLI
is installed. The worker lives under `~/.claude/skills/session-review/` and the
`SessionEnd` command is merged into `~/.claude/settings.json`. With
`CLAUDE_CONFIG_DIR` set, full installs use that directory for both the Claude
skill copies and hook settings. Start a new local Claude Code session to load
the hook. Ordinary Claude chats use a separate runtime.

## Antigravity and Gemini CLI

Full installs copy the [personal discovery manifest](../../common/antigravity/skills.json)
to `~/.gemini/config/skills.json` only when the installer finds the `agy` or
`antigravity` command or the Antigravity app in a standard macOS Applications directory.
Antigravity resolves the entry relative to the manifest directory, so it finds
`~/.agents/skills/` under the current user's home. As with other managed file
copies, a full install backs up an existing manifest before replacing it.
Gemini CLI alone already discovers the same personal skills directory and does
not trigger installation of this manifest. If you add Antigravity later, rerun
the full installer to register the directory.

See [Antigravity customization discovery](https://antigravity.google/docs/customization-discovery/#paths-and-patterns)
and [Gemini CLI skill discovery](https://geminicli.com/docs/cli/skills/#discovery-tiers).
