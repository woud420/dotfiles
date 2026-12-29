# Customization

## Local overrides

Keep machine-specific settings in files outside the repository:

| Local file | Use |
| --- | --- |
| `~/.config/shell/local.sh` | Exports, paths, aliases, and functions; sourced at the end by zsh and bash |
| `~/.ssh/config` | Machine host entries and identity-file paths |

SSH has different precedence: the installer prepends
`Include ~/.ssh/config.dotfiles`, and OpenSSH keeps the first scalar value it
reads. A later local `Host` block cannot override a shared scalar already set
for that host. Change shared defaults in [`common/ssh/config`](../../common/ssh/config)
when that policy should change across machines.

## Shared shell behavior

Edit shell startup and prompts in [`common/shell/`](../../common/shell/) and
modules in [`common/shell-functions/`](../../common/shell-functions/README.md).
Several modules are intentionally disabled stubs; adding an implementation
requires checking both Bash and Zsh rather than assuming every filename is active.

## Editors

Edit shared mappings, plugins, and settings under [`.vim/`](../../.vim/).
[`common/nvim/init.vim`](../../common/nvim/init.vim) loads that configuration
instead of maintaining a separate mapping set. The installer copies CoC settings
to both editors. Follow the [editor validation procedure](validation.md#editor-changes)
after changing behavior.

## Commit messages

The shared Git config points `commit.template` at
`~/.config/git/commit-template.md`, copied from
[`common/git/commit-template.md`](../../common/git/commit-template.md) during a
full install. It provides a commented guide to
[Conventional Commits](https://www.conventionalcommits.org/en/v1.0.0/), including
optional scope, body, breaking-change markers, and trailers.

Run `git commit` to open the template in your editor. With Git's default comment
handling, the guidance is removed from the saved message. `git commit -m` and
the `git cm` alias supply a message directly and bypass the template. The template
provides guidance; it does not enforce a commit format.

## Git trace2 (git-ai)

git-ai points Git's trace2 events at its daemon through an absolute socket path,
which differs on every machine. The shared `.gitconfig` therefore includes
`~/.config/git/trace2.gitconfig`, and a full install moves any `trace2.*`
settings it finds in `~/.gitconfig` into that file before replacing it. Git
ignores the include when the file is missing. The include is for trace2 only;
other settings stay in the shared config.

`git-ai install-hooks` and `git-ai upgrade` still write the block into
`~/.gitconfig` (tracked in ENG-998), so the next install moves it again. Do not
write `~` in `trace2.eventTarget`: Git does not expand it there and turns tracing off.

## Personal Git hooks

The shared `.gitconfig` sets `core.hooksPath = ~/.config/git/hooks`.
The hooks delegate to supported repo hooks first. Pre-commit then checks likely
secrets, conflict markers, oversized files, and generated-looking files; common
lockfiles are allowlisted. Pre-push can run a configured repository check.

```bash
git config jm.hooks.prePushCommand "make check"
git config jm.hooks.runRepoHooks false
JM_GIT_HOOKS=0 git commit ...
JM_ALLOW_GENERATED_EDITS=1 git commit ...
```

The second command disables repo-controlled hook delegation in an untrusted clone.
The last two are one-command overrides. See the
[hook reference](../../common/git/hooks/README.md) for delegated hook paths,
size limits, and other switches.

`make install-git-hooks` copies only the hooks and sets the global hooks path.
That direct Make target does not use the installer's backup/audit workflow;
use the regular installer when that protection is needed.

## Themes and platform configuration

macOS Kitty configuration lives in [`darwin/kitty.conf`](../../darwin/kitty.conf);
Linux uses [`linux/common/kitty.conf`](../../linux/common/kitty.conf).
Shared named themes live in [`common/themes/`](../../common/themes/).
Arch's selected theme is an overlay under
[`linux/arch/.config/kitty/`](../../linux/arch/.config/kitty/). Vim and Neovim
load a per-platform theme overlay: the Arch one
([`linux/arch/.vim/settings/theme-overlay.vim`](../../linux/arch/.vim/settings/theme-overlay.vim))
matches the Kitty background, and the macOS one
([`darwin/.vim/settings/theme-overlay.vim`](../../darwin/.vim/settings/theme-overlay.vim))
keeps stock Mocha. Inside SSH sessions no overlay loads, because the session is
drawn in the client's terminal; Vim uses stock Mocha there.

Make shared changes in `common/` and platform changes in `darwin/` or `linux/`.
Live files are copies: edit repository sources when a change should survive
reinstallation, preview the relevant mode, and validate before applying it.
Use local overrides for differences that should stay on one machine.
