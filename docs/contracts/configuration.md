# Configuration

These paths describe regular installation. Some are skipped in minimal mode;
preserving mode has its own limited [scope](installer.md#preserving-an-existing-setup).
[`install.sh`](../../install.sh) is the source of truth for selection.

## Managed paths

| Repository source | Destination | Notes |
| --- | --- | --- |
| `common/shell/.bashrc`, `.zshrc`, `.bash_profile` | `~/.bashrc`, `~/.zshrc`, `~/.bash_profile` | Interactive shell setup |
| `common/shell/.bashrc.server` | `~/.bashrc` | Server Bash in minimal mode |
| `common/shell/.gnu_aliases`, `.dircolors` | `~/.gnu_aliases`, `~/.dircolors` | GNU aliases and colors |
| `common/shell-functions/*.sh` | `~/.config/shell-functions/` | Shared modules, including disabled stubs |
| `common/shell-functions/ssh/` | `~/.config/shell-functions/ssh/` | Rex label script and, on macOS, Ghostty tab script |
| `common/git/.gitconfig` | `~/.gitconfig` | Aliases, hooks path, commit template, the trace2 include, and shared Git policy |
| `common/git/.gitignore_global` | `~/.config/git/ignore` | Global ignores |
| `common/git/commit-template.md` | `~/.config/git/commit-template.md` | Commit template |
| `common/git/hooks/*`, excluding its README | `~/.config/git/hooks/` | Global pre-commit/pre-push hooks |
| `common/ssh/config` | `~/.ssh/config.dotfiles` | Included from local `~/.ssh/config`. On macOS the installer prepends `darwin/ssh/kex.conf` when both the system and shell SSH clients support it. |
| `linux/arch/sshd/05-pq-kex.conf` | `/etc/ssh/sshd_config.d/05-pq-kex.conf` | Arch with sshd and OpenSSH 9.9+, full mode only. Post-quantum-only sshd key exchange; see the [SSH server guide](../operations/ssh-server.md) |
| `linux/arch/rex/rex.conf` | `/etc/pacman.d/rex.conf`, plus one `Include` line in `/etc/pacman.conf` | Arch, full mode only. Rex pacman repository, verified with the vendored `linux/arch/rex/rex.asc` key; see the [Rex server guide](../operations/rex-server.md) |
| `darwin/kitty.conf` or `linux/common/kitty.conf` | `~/.config/kitty/kitty.conf` | Selected by OS |
| `darwin/ssh_dock.py` | `~/.config/kitty/ssh_dock.py` | macOS Kitty watcher for interactive SSH logins |
| `common/themes/*.conf` | `~/.config/kitty/` | Shared themes |
| `linux/arch/.config/kitty/*.conf` | `~/.config/kitty/` | Arch theme overrides |
| `common/htop/htoprc` | `~/.config/htop/htoprc` | htop settings |
| `.vim/` configuration files and `settings/*.vim` | `~/.vim/` | Vimscript, mappings, plugins, and CoC JSON |
| `linux/arch/.vim/settings/theme-overlay.vim` or `darwin/.vim/settings/theme-overlay.vim` | `~/.vim/settings/theme-overlay.vim` | Selected by OS: Arch personal-pink background, macOS stock Mocha; none elsewhere. Not loaded inside SSH sessions |
| (none) | `~/.vimrc` | Backed up and removed: Vim ignores `~/.vim/vimrc` while any `~/.vimrc` exists |
| `common/nvim/init.vim` | `~/.config/nvim/init.vim` | Loads `~/.vim/vimrc` |
| `.vim/coc-settings.json` | `~/.config/nvim/coc-settings.json` | CoC settings shared with Vim |
| `scripts/sudo-askpass.sh`, `scripts/vim-plug-update.sh` | `~/.local/bin/sudo-askpass`, `~/.local/bin/vim-plug-update` | GUI sudo helper and plugin updater |
| `darwin/launchd/com.woud420.vim-plug-update.plist` | `~/Library/LaunchAgents/` | macOS weekly plugin schedule |
| `linux/common/systemd/vim-plug-update.{service,timer}` | `~/.config/systemd/user/` | Linux schedule when systemctl is available |
| Tracked files in `linux/arch/.config/` | Matching paths under `~/.config/` | Arch desktop, full mode only |
| `linux/arch/bin/sway` | `/usr/local/bin/sway` | Arch, full mode only; installed with sudo. Adds `--unsupported-gpu` so SDDM can start SwayFX on NVIDIA |
| `linux/arch/firefox/` theme/settings files | Selected Firefox profile | Arch, with an existing profile |
| `common/ai-context/AGENTS.md` plus the platform `ai-context/machine.md` | `~/.codex/AGENTS.md`, `~/.claude/CLAUDE.md` | Agent instructions, for each installed assistant; replaces existing files (backed up) |
| Selected Git-tracked files in `private/skills/` | `~/.agents/skills/`, plus `~/.claude/skills/` when `claude` is installed | See [private skills](../operations/private-skills.md) for preserving-mode destinations |

## Shell commands

The interactive shell configs source `~/.config/shell-functions/*.sh` and then
their local overrides. The [module index](../../common/shell-functions/README.md)
distinguishes active modules from deliberately disabled stubs.

| Command | Behavior | Dependency |
| --- | --- | --- |
| `vi`, `vim`, `vimdiff` | Prefer Neovim; `vimdiff` uses `nvim -d` | Neovim, with Vim fallback |
| `which` | Reports shell aliases/functions as well as executables | Shared lookup module |
| `git ch` | Fuzzy branch checkout with preview | Git and fzf |
| `git flog` | Interactive commit browser | Git and fzf |
| `git fadd` | Interactive staging with diff preview | Git and fzf |
| `git llog` | Fuzzy history search | Git and fzf |
| `git st`, `git cm`, `git lg` | Status, commit, and graph log shortcuts | Git |
| `k`, `kctx` | kubectl shortcut and fuzzy context selection | kubectl; fzf for `kctx` |
| `pbcopy`, `pbpaste` on Linux | Clipboard parity through wl-clipboard | `wl-copy`, `wl-paste` |
| `Ctrl-R`, `Ctrl-T`, `Alt-C` | fzf history search, file picker, and directory jump in Bash and Zsh | fzf 0.48+ (`fzf --zsh`, `fzf --bash`) or `~/.fzf.*` from the git installer |
| `ls`, `grep` | Colored output with the shared dircolors palette in both shells | GNU coreutils; `gls`/`gdircolors` on macOS |
| `sudo -A` on Linux | Uses the installed askpass helper through `SUDO_ASKPASS`, which is not set on macOS | Helper and a supported GUI prompt tool |

`EDITOR` and `VISUAL` prefer Neovim when it is available. Both editors use
shared Vimscript settings and `~/.vim/plugged`; Neovim reads its CoC JSON from
`~/.config/nvim/`. Neovim adds tree-sitter highlighting and indentation through
nvim-treesitter's `main` branch, which needs `tree-sitter-cli` plus a C
compiler to build parsers under `~/.local/share/nvim/site/`; without the CLI the
regex syntax files keep highlighting. Interactive sessions build missing
parsers in the background; headless runs (the installer, the weekly updater,
CI) wait for the build so no parser is left without its queries. Python and
YAML keep Vim's built-in
indent scripts in both editors because tree-sitter indentation is still
experimental for them. CoC runs `ruff server` for Python linting and
format on save; ruff comes from the platform package lists. C and C++ use
`clangd` through coc-clangd.

## Local ownership

`.config/shell/local.sh` is the local extension point.
The local SSH file retains machine host entries and identity paths, but its
prepended shared Include affects precedence. See
[customization](../operations/customization.md) before changing defaults.

Package inventories remain in [`darwin/Brewfile`](../../darwin/Brewfile) and
`linux/<distro>/packages.list`; Arch also has
[`packages-aur.list`](../../linux/arch/packages-aur.list). These files define
requested packages without duplicating their inventories in the README.
