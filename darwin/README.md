# macOS configuration

[`Brewfile`](Brewfile) defines Homebrew packages and apps. [`kitty.conf`](kitty.conf)
provides macOS terminal settings; [`.vim/settings/theme-overlay.vim`](.vim/settings/theme-overlay.vim)
is the macOS Vim theme overlay (stock Mocha); `launchd/` holds the plugin update
schedule and `ai-context/` holds machine guidance.

- [Installation and mode selection](../docs/operations/installation.md).
- [Keep an existing Mac workflow](../docs/operations/installation.md#existing-mac-workflow).
- [Customization](../docs/operations/customization.md).
- [Maintenance and plugin scheduling](../docs/operations/maintenance.md).

## SSH host label

In local interactive Bash or Zsh, `ssh staging` and `ssh -J gateway user@staging`
both show `🏘️ [staging]` until SSH exits. The [shell function](../common/shell-functions/ssh.sh)
uses the alias or address you typed and passes the original arguments to SSH.
Remote commands, pipes and `ssh -N` skip the label. Use `command ssh staging`
to bypass it for a login.

| Terminal | Where the label appears |
| --- | --- |
| Kitty 0.50+ | A temporary left dock alongside nonblank rows from this login |
| Ghostty 1.4+ | The terminal title, shown in the tab while that split has focus |
| Superlogical Rex | The current terminal block's label in the pane header |

Ghostty and Rex restore the previous name unless you renamed it during SSH.
Suspending SSH releases the title. Use `fg` or `fg %1` to show the host again.
The shell tracks the suspended job and saves the current title on each resume.
Existing `fg` aliases and functions take precedence. Use `builtin fg` to bypass
the label. Ghostty uses AppleScript and respects pinned tab names.
If macOS Automation is unavailable, it sets a normal
terminal title that remote programs may overwrite. The shell clears the host
label when SSH exits.
In Rex, make sure the pane header is visible under Settings → Interface → Panes.
The Mac [Brewfile](Brewfile) installs [Superlogical Rex](https://formulae.brew.sh/cask/rex-app)
with `cask "rex-app"`. The separate `rex` formula installs Rexify and conflicts
with the bundled `rex` command.

The [Kitty watcher](ssh_dock.py) uses an invisible OSC 133 marker to follow
the start of the connection through scrolling and rewrapping. It draws into
a separate grid and shortens long names to fit. Global remote control stays
off. Suspending SSH hides the dock. Running `fg` starts labeling again from
the resumed cursor, leaving the intervening local output alone. All three labels stay out of copied terminal text. A hostname printed by
the remote prompt itself remains selectable. Kitty skips the duplicate label
when it recognizes the dotfiles prompt.

The installer tests run the [shell checks](../scripts/test-ssh-labels.py)
against a disposable home. Run them separately with Python 3 and the
[screen tests](../scripts/test-ssh-dock.py) with Kitty's bundled Python.

```sh
python3 scripts/test-ssh-labels.py
kitty +runpy 'import runpy; runpy.run_path("scripts/test-ssh-dock.py")'
```
