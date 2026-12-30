#!/usr/bin/env bash
# ===== Universal Dotfiles Installer =====
# Works on macOS, Linux (Ubuntu/Debian, Arch, RHEL/CentOS, Alpine)
# Usage: ./install.sh [--minimal] [--no-packages] [--preserve-existing] [--dry-run] [--check] [--backup-only] [--doctor]
#
# Installation Order:
# 1. OS Detection & Environment Setup
# 2. Package Installation (optional)
# 3. Configuration Installation:
#    - Shell configs (foundation)
#    - Git configuration + personal git hooks
#    - Shared SSH defaults (via Include)
#    - sshd post-quantum-only key exchange (arch only, when sshd is installed)
#    - Rex: signed pacman repo, rex package, server at boot (arch only)
#    - Shell functions & sudo-askpass helper
#    - Terminal configs (kitty, htop)
#    - Linux desktop configs (sway/waybar/gtk, arch only)
#    - Vim/Neovim setup (plugins, CoC compilation)
#    - Weekly vim plugin update schedule (systemd timer / launchd agent)
#    - Optional tools (fzf, etc.)
#    - Shared agent instructions for installed assistants (Codex, Claude Code)
#    - Private agent skills (when the authenticated submodule is available)
#
# Features:
# - Auto-detects OS and environment (local/remote/container)
# - Creates backups before changes (path-preserving, with an audit log)
# - Installs regular file copies, not symlinks
# - Compiles CoC.nvim automatically

set -e

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
PURPLE='\033[0;35m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# Configuration
DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKUP_DIR="${DOTFILES_BACKUP_DIR:-$HOME/.dotfiles-backup-$(date +%Y%m%d_%H%M%S)}"
AUDIT_LOG=""
INSTALL_ARGS="$*"
MINIMAL_MODE=false
INSTALL_PACKAGES=true
DRY_RUN=false
CHECK_MODE=false
BACKUP_ONLY=false
DOCTOR_MODE=false
PRESERVE_EXISTING=false
CHECKED_FILES=0
CHECK_FAILURES=0
BACKED_UP_FILES=0
DOCTOR_FAILURES=0
SUDO_CMD=(sudo)
if [[ -n "${SUDO_ASKPASS:-}" && -x "${SUDO_ASKPASS}" ]]; then
    SUDO_CMD=(sudo -A)
fi

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --minimal)
            MINIMAL_MODE=true
            shift
            ;;
        --no-packages)
            INSTALL_PACKAGES=false
            shift
            ;;
        --preserve-existing)
            PRESERVE_EXISTING=true
            INSTALL_PACKAGES=false
            shift
            ;;
        --dry-run)
            DRY_RUN=true
            shift
            ;;
        --check)
            CHECK_MODE=true
            INSTALL_PACKAGES=false
            shift
            ;;
        --backup-only)
            BACKUP_ONLY=true
            INSTALL_PACKAGES=false
            shift
            ;;
        --doctor)
            DOCTOR_MODE=true
            INSTALL_PACKAGES=false
            shift
            ;;
        --copy)
            # Historical no-op: copied files are now the only install mode.
            shift
            ;;
        -h|--help)
            echo "Usage: $0 [OPTIONS]"
            echo "  --minimal       Install minimal config (no fancy tools)"
            echo "  --no-packages   Skip package installation"
            echo "  --preserve-existing  Keep active Mac configs; add safe helpers/themes and sync active skills"
            echo "  --dry-run       Show what would be done without doing it"
            echo "  --check         Compare managed live files with the repo"
            echo "  --backup-only   Back up managed live files without installing"
            echo "  --doctor        Check runtime dependencies for this machine"
            echo "  --copy          No-op; files are always copied"
            echo "  -h, --help      Show this help"
            exit 0
            ;;
        *)
            echo "Unknown option: $1"
            exit 1
            ;;
    esac
done

mode_count=0
[[ "$CHECK_MODE" == "true" ]] && mode_count=$((mode_count + 1))
[[ "$BACKUP_ONLY" == "true" ]] && mode_count=$((mode_count + 1))
[[ "$DOCTOR_MODE" == "true" ]] && mode_count=$((mode_count + 1))
if [[ "$mode_count" -gt 1 ]]; then
    echo "Choose only one of --check, --backup-only, or --doctor"
    exit 1
fi
if [[ "$PRESERVE_EXISTING" == "true" ]] && { [[ "$mode_count" -gt 0 ]] || [[ "$MINIMAL_MODE" == "true" ]]; }; then
    echo "--preserve-existing can only be combined with --dry-run, --no-packages, or --copy"
    exit 1
fi

# Logging functions
log_info() {
    echo -e "${BLUE}[INFO]${NC} $1"
}

log_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

log_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

log_step() {
    echo -e "${PURPLE}[STEP]${NC} $1"
}

state_only_mode() {
    [[ "$CHECK_MODE" == "true" || "$BACKUP_ONLY" == "true" ]]
}

is_arch_family() {
    [[ "$DISTRO" == "arch" ]]
}

init_audit() {
    if [[ "$DRY_RUN" == "true" ]] || [[ "$CHECK_MODE" == "true" ]] || [[ -n "$AUDIT_LOG" ]]; then
        return
    fi

    mkdir -p "$BACKUP_DIR"
    AUDIT_LOG="$BACKUP_DIR/install-audit.tsv"
    {
        printf '# dotfiles install audit\n'
        printf '# started_at\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        printf '# dotfiles_dir\t%s\n' "$DOTFILES_DIR"
        printf '# args\t%s\n' "$INSTALL_ARGS"
        printf 'timestamp\taction\tsource\ttarget\tdetail\n'
    } > "$AUDIT_LOG"
}

audit_action() {
    local action="$1"
    local source="${2:-}"
    local target="${3:-}"
    local detail="${4:-}"

    if [[ "$DRY_RUN" == "true" ]] || [[ "$CHECK_MODE" == "true" ]]; then
        return
    fi

    init_audit
    printf '%s\t%s\t%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$action" "$source" "$target" "$detail" >> "$AUDIT_LOG"
}

backup_path_for() {
    local file="$1"
    local relative

    case "$file" in
        "$HOME"/*)
            relative="${file#"$HOME"/}"
            ;;
        *)
            relative="absolute/${file#/}"
            ;;
    esac

    printf '%s/files/%s' "$BACKUP_DIR" "$relative"
}

# OS Detection
detect_os() {
    if [[ "$OSTYPE" == "darwin"* ]]; then
        OS="macos"
        DISTRO="macos"
    elif [[ -f /etc/os-release ]]; then
        # shellcheck disable=SC1091
        source /etc/os-release
        OS="linux"
        DISTRO="${ID,,}" # Convert to lowercase
    elif [[ -f /etc/redhat-release ]]; then
        OS="linux"
        DISTRO="rhel"
    elif [[ -f /etc/alpine-release ]]; then
        OS="linux"
        DISTRO="alpine"
    else
        OS="unknown"
        DISTRO="unknown"
    fi

    log_info "Detected OS: $OS, Distribution: $DISTRO"
}

# Container/Environment Detection
# shellcheck disable=SC2034
detect_environment() {
    if [[ -f /.dockerenv ]] || [[ -n "$CONTAINER" ]]; then
        ENVIRONMENT="container"
        if [[ -n "${DOTFILES_FULL_INSTALL:-}" ]]; then
            log_info "Container detected, but DOTFILES_FULL_INSTALL is set; keeping full install"
        else
            MINIMAL_MODE=true
            log_info "Container environment detected, enabling minimal mode"
        fi
    elif [[ -n "$SSH_CONNECTION" ]] || [[ -n "$SSH_CLIENT" ]]; then
        ENVIRONMENT="remote"
        log_info "Remote SSH session detected"
    else
        ENVIRONMENT="local"
        log_info "Local environment detected"
    fi
}

# Package installation functions
install_packages_macos() {
    if ! command -v brew >/dev/null 2>&1; then
        log_step "Installing Homebrew..."
        if [[ "$DRY_RUN" == "false" ]]; then
            /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
        else
            log_info "Would install Homebrew"
        fi
    fi

    log_step "Installing packages from Brewfile..."
    if [[ "$DRY_RUN" == "false" ]]; then
        brew bundle --file="$DOTFILES_DIR/darwin/Brewfile" || log_warning "Some packages failed to install"
    else
        log_info "Would run: brew bundle --file=$DOTFILES_DIR/darwin/Brewfile"
    fi
}

install_arch_aur_packages() {
    local package_list="$DOTFILES_DIR/linux/arch/packages-aur.list"
    [[ -f "$package_list" ]] || return 0

    local packages=()
    local package
    while IFS= read -r package; do
        [[ -n "$package" ]] || continue
        if ! pacman -Q "$package" >/dev/null 2>&1; then
            packages+=("$package")
        fi
    done < <(sed '/^[[:space:]]*#/d; /^[[:space:]]*$/d' "$package_list")

    if [[ "${#packages[@]}" -eq 0 ]]; then
        log_info "AUR packages are already installed"
        return 0
    fi

    local helper=""
    local candidate
    for candidate in yay paru; do
        if command -v "$candidate" >/dev/null 2>&1; then
            helper="$candidate"
            break
        fi
    done

    if [[ -z "$helper" ]]; then
        log_warning "No AUR helper found; install packages from $package_list manually"
        return 0
    fi

    if [[ "$DRY_RUN" == "false" ]]; then
        log_step "Installing missing AUR packages from $package_list with $helper..."
        "$helper" -S --needed --noconfirm "${packages[@]}" \
            || log_warning "Some AUR packages failed to install"
    else
        log_info "Would install ${#packages[@]} missing packages from $package_list with $helper"
    fi
}

install_arch_packages() {
    local package_list="$1"
    local packages=()
    local package

    local queried=0 unavailable=0
    while IFS= read -r package; do
        [[ -n "$package" ]] || continue
        if pacman -Q "$package" >/dev/null 2>&1; then
            continue
        fi
        queried=$((queried + 1))
        if pacman -Si "$package" >/dev/null 2>&1; then
            packages+=("$package")
        else
            unavailable=$((unavailable + 1))
            log_warning "Skipping unavailable Arch package: $package"
        fi
    done < <(sed '/^[[:space:]]*#/d; /^[[:space:]]*$/d' "$package_list")

    # Every queried package unknown almost certainly means the sync database
    # is missing or stale, not that the whole list is invalid.
    if [[ "$queried" -gt 0 && "$unavailable" -eq "$queried" ]]; then
        log_error "No queried package exists in the pacman sync DB; run 'sudo pacman -Sy' and re-run the installer"
    fi

    if [[ "${#packages[@]}" -eq 0 ]]; then
        log_info "Official Arch packages are already installed"
        return 0
    fi

    if "${SUDO_CMD[@]}" pacman -S --needed --noconfirm "${packages[@]}"; then
        return 0
    fi

    log_warning "Batch install failed; retrying missing packages individually"
    for package in "${packages[@]}"; do
        pacman -Q "$package" >/dev/null 2>&1 && continue
        "${SUDO_CMD[@]}" pacman -S --needed --noconfirm "$package" \
            || log_warning "Failed to install Arch package: $package"
    done
}

install_packages_linux() {
    local package_list=""

    case "$DISTRO" in
        ubuntu|debian)
            package_list="$DOTFILES_DIR/linux/debian/packages.list"
            if [[ "$DRY_RUN" == "false" ]]; then
                log_step "Updating package lists..."
                "${SUDO_CMD[@]}" apt-get update
                log_step "Installing packages from $package_list..."
                grep -v '^#' "$package_list" | grep -v '^$' | xargs "${SUDO_CMD[@]}" apt-get install -y
            else
                log_info "Would run: apt-get update && install packages from $package_list"
            fi
            ;;
        arch)
            package_list="$DOTFILES_DIR/linux/arch/packages.list"
            if [[ "$DRY_RUN" == "false" ]]; then
                log_step "Installing packages from $package_list..."
                install_arch_packages "$package_list"
                install_arch_aur_packages
            else
                log_info "Would install packages from $package_list with pacman"
                install_arch_aur_packages
            fi
            ;;
        rhel|centos|fedora)
            package_list="$DOTFILES_DIR/linux/fedora/packages.list"
            if [[ "$DRY_RUN" == "false" ]]; then
                log_step "Installing packages from $package_list..."
                if command -v dnf >/dev/null 2>&1; then
                    grep -v '^#' "$package_list" | grep -v '^$' | xargs "${SUDO_CMD[@]}" dnf install -y
                else
                    grep -v '^#' "$package_list" | grep -v '^$' | xargs "${SUDO_CMD[@]}" yum install -y
                fi
            else
                log_info "Would install packages from $package_list with yum/dnf"
            fi
            ;;
        alpine)
            package_list="$DOTFILES_DIR/linux/alpine/packages.list"
            if [[ "$DRY_RUN" == "false" ]]; then
                log_step "Installing packages from $package_list..."
                grep -v '^#' "$package_list" | grep -v '^$' | xargs "${SUDO_CMD[@]}" apk add --no-cache
            else
                log_info "Would install packages from $package_list with apk"
            fi
            ;;
        *)
            log_warning "Unknown Linux distribution: $DISTRO. Skipping package installation."
            ;;
    esac
}

# Backup existing files (path-preserving: mirrors directory structure under BACKUP_DIR)
backup_file() {
    local file="$1"
    [[ "$CHECK_MODE" == "true" ]] && return 0
    if [[ -f "$file" ]] || [[ -L "$file" ]]; then
        if [[ "$DRY_RUN" == "false" ]]; then
            local backup_path
            backup_path="$(backup_path_for "$file")"
            mkdir -p "$(dirname "$backup_path")"
            if [[ -e "$backup_path" ]] || [[ -L "$backup_path" ]]; then
                audit_action "backup-skip" "$file" "$backup_path" "existing backup retained"
            else
                cp -a "$file" "$backup_path"
                BACKED_UP_FILES=$((BACKED_UP_FILES + 1))
                audit_action "backup" "$file" "$backup_path" "existing target preserved"
                log_info "Backed up $file to $backup_path"
            fi
        else
            log_info "Would backup: $file -> $(backup_path_for "$file")"
        fi
    fi
}

# Replace any symlinked ancestor of a target path that resolves into the
# repo checkout with a real directory. Without this, a legacy symlink like
# ~/.vim -> repo/.vim would make install_file delete the REPO's file and
# then copy the source onto itself.
materialize_target_dir() {
    local dir="$1"
    local ancestor="$dir"
    local chain=()
    while [[ "$ancestor" != "$HOME" && "$ancestor" != "/" && -n "$ancestor" ]]; do
        chain+=("$ancestor")
        ancestor="$(dirname "$ancestor")"
    done
    # Check from the top down so the outermost symlink is replaced first.
    # Compare physical paths: DOTFILES_DIR may itself contain symlinks.
    local i seg resolved repo_real
    repo_real="$(cd "$DOTFILES_DIR" 2>/dev/null && pwd -P || printf '%s' "$DOTFILES_DIR")"
    for (( i=${#chain[@]}-1; i>=0; i-- )); do
        seg="${chain[$i]}"
        if [[ -L "$seg" ]]; then
            resolved="$(cd "$seg" 2>/dev/null && pwd -P || true)"
            case "$resolved" in
                "$repo_real"|"$repo_real"/*)
                    log_warning "Replacing legacy symlink into the repo: $seg -> $resolved"
                    rm -f "$seg"
                    mkdir -p "$seg"
                    audit_action "unlink" "$resolved" "$seg" "replaced repo symlink with real directory"
                    ;;
            esac
        fi
    done
}

# Check-mode counterpart of materialize_target_dir: a symlinked ancestor into
# the repo means install and check would disagree about this HOME.
CHECKED_SYMLINK_ANCESTORS=""
check_ancestor_symlinks() {
    local seg="$1" repo_real resolved
    repo_real="$(cd "$DOTFILES_DIR" 2>/dev/null && pwd -P || printf '%s' "$DOTFILES_DIR")"
    while [[ "$seg" != "$HOME" && "$seg" != "/" && -n "$seg" ]]; do
        if [[ -L "$seg" ]]; then
            resolved="$(cd "$seg" 2>/dev/null && pwd -P || true)"
            case "$resolved" in
                "$repo_real"|"$repo_real"/*)
                    # Report each offending ancestor once, not per managed file
                    case "$CHECKED_SYMLINK_ANCESTORS" in
                        *":$seg:"*) ;;
                        *)
                            CHECKED_SYMLINK_ANCESTORS="$CHECKED_SYMLINK_ANCESTORS:$seg:"
                            log_error "Symlinked directory into the repo: $seg -> $resolved"
                            CHECK_FAILURES=$((CHECK_FAILURES + 1))
                            ;;
                    esac
                    return 0
                    ;;
            esac
        fi
        seg="$(dirname "$seg")"
    done
}

# Install a regular copied file
install_file() {
    local source="$1"
    local target="$2"
    local target_dir
    target_dir="$(dirname "$target")"

    # git ls-files enumerations list tracked files even when deleted from the
    # worktree; a missing source must not abort the install (set -e) or be
    # misreported as target drift in check mode.
    if [[ ! -f "$source" ]]; then
        log_warning "Source missing (deleted from worktree?): $source"
        return 0
    fi

    if [[ "$CHECK_MODE" == "true" ]]; then
        CHECKED_FILES=$((CHECKED_FILES + 1))
        check_ancestor_symlinks "$target_dir"
        if [[ -L "$target" ]]; then
            log_error "Symlink where a regular copy is required: $target"
            CHECK_FAILURES=$((CHECK_FAILURES + 1))
        elif [[ ! -f "$target" ]]; then
            log_error "Missing: $target"
            CHECK_FAILURES=$((CHECK_FAILURES + 1))
        elif ! cmp -s "$source" "$target"; then
            log_error "Changed: $target"
            CHECK_FAILURES=$((CHECK_FAILURES + 1))
        elif [[ -x "$source" && ! -x "$target" ]]; then
            log_error "Not executable: $target"
            CHECK_FAILURES=$((CHECK_FAILURES + 1))
        fi
        return 0
    fi

    if [[ "$BACKUP_ONLY" == "true" ]]; then
        backup_file "$target"
        return 0
    fi

    if [[ "$DRY_RUN" == "false" ]]; then
        # Create target directory if it doesn't exist
        materialize_target_dir "$target_dir"
        mkdir -p "$target_dir"
        audit_action "mkdir" "" "$target_dir" "ensure target directory"

        # Remove existing file/link
        if [[ -e "$target" ]] || [[ -L "$target" ]]; then
            backup_file "$target"
            rm -f "$target"
            audit_action "remove" "" "$target" "replace existing target"
        fi

        cp -f "$source" "$target"
        audit_action "copy" "$source" "$target" "regular file copy"
        log_success "Copied $source -> $target"
    else
        log_info "Would copy: $source -> $target"
    fi
}

# Install shell configurations
install_shell_configs() {
    log_step "Installing shell configurations..."

    # Determine which shell config to use
    if [[ "$MINIMAL_MODE" == "true" ]]; then
        backup_file "$HOME/.bashrc"
        install_file "$DOTFILES_DIR/common/shell/.bashrc.server" "$HOME/.bashrc"
    else
        # Install both bash and zsh configs
        backup_file "$HOME/.bashrc"
        backup_file "$HOME/.zshrc"
        backup_file "$HOME/.bash_profile"
        
        install_file "$DOTFILES_DIR/common/shell/.bashrc" "$HOME/.bashrc"
        install_file "$DOTFILES_DIR/common/shell/.zshrc" "$HOME/.zshrc"
        install_file "$DOTFILES_DIR/common/shell/.bash_profile" "$HOME/.bash_profile"
    fi

    # GNU aliases and dircolors
    backup_file "$HOME/.gnu_aliases"
    backup_file "$HOME/.dircolors"
    install_file "$DOTFILES_DIR/common/shell/.gnu_aliases" "$HOME/.gnu_aliases"
    install_file "$DOTFILES_DIR/common/shell/.dircolors" "$HOME/.dircolors"
}

# git-ai writes trace2 settings, with an absolute socket path for this machine, into
# ~/.gitconfig. Move them to the file the shared config includes, so installing the
# shared copy keeps them.
preserve_git_trace2() {
    local current="$HOME/.gitconfig"
    local local_file="$HOME/.config/git/trace2.gitconfig"
    local settings line

    [[ -f "$current" ]] || return 0
    settings="$(git config --file "$current" --get-regexp '^trace2\.' 2>/dev/null)" || return 0

    backup_file "$local_file"
    if state_only_mode; then
        return 0
    fi
    if [[ "$DRY_RUN" == "true" ]]; then
        log_info "Would move trace2 settings from $current to $local_file"
        return 0
    fi

    mkdir -p "$(dirname "$local_file")"
    git config --file "$local_file" --remove-section trace2 2>/dev/null || true
    while IFS= read -r line; do
        if [[ "$line" == *" "* ]]; then
            git config --file "$local_file" --add "${line%% *}" "${line#* }"
        else
            git config --file "$local_file" --add "$line" true
        fi
    done <<< "$settings"
    audit_action "move" "$current" "$local_file" "trace2 settings kept for this machine"
    log_info "Moved trace2 settings to $local_file"
}

# Install git configuration
install_git_config() {
    log_step "Installing git configuration..."

    preserve_git_trace2
    backup_file "$HOME/.gitconfig"
    install_file "$DOTFILES_DIR/common/git/.gitconfig" "$HOME/.gitconfig"
    
    # Global gitignore
    install_file "$DOTFILES_DIR/common/git/.gitignore_global" "$HOME/.config/git/ignore"
    install_file "$DOTFILES_DIR/common/git/commit-template.md" "$HOME/.config/git/commit-template.md"
}

# Install personal global Git hooks
install_git_hooks() {
    log_step "Installing personal git hooks..."

    local hooks_src="$DOTFILES_DIR/common/git/hooks"
    local hooks_dest="$HOME/.config/git/hooks"

    if [[ ! -d "$hooks_src" ]]; then
        log_warning "Git hooks source not found: $hooks_src"
        return
    fi

    if state_only_mode; then
        for hook_file in "$hooks_src"/*; do
            if [[ -f "$hook_file" && "$(basename "$hook_file")" != "README.md" ]]; then
                install_file "$hook_file" "$hooks_dest/$(basename "$hook_file")"
            fi
        done
    elif [[ "$DRY_RUN" == "false" ]]; then
        mkdir -p "$hooks_dest"
        for hook_file in "$hooks_src"/*; do
            if [[ -f "$hook_file" && "$(basename "$hook_file")" != "README.md" ]]; then
                install_file "$hook_file" "$hooks_dest/$(basename "$hook_file")"
                chmod +x "$hooks_dest/$(basename "$hook_file")"
            fi
        done
        # core.hooksPath is set by the installed ~/.gitconfig
        log_success "Installed git hooks to $hooks_dest"
    else
        log_info "Would install hooks from $hooks_src to $hooks_dest"
    fi
}

# Install shared SSH config without replacing machine-local host entries:
# the shared file lands at ~/.ssh/config.dotfiles and is included before the
# existing ~/.ssh/config content. Shared scalar defaults therefore win under
# OpenSSH's first-value semantics; identity files remain machine-local.
install_ssh_config() {
    local src="$DOTFILES_DIR/common/ssh/config"
    local macos_kex="$DOTFILES_DIR/darwin/ssh/kex.conf" generated=""
    [[ -f "$src" ]] || return 0

    log_step "Installing shared SSH config..."
    if [[ "$OS" == "macos" ]] &&
        /usr/bin/ssh -G -F "$macos_kex" localhost >/dev/null 2>&1 &&
        ssh -G -F "$macos_kex" localhost >/dev/null 2>&1; then
        generated="$(mktemp "${TMPDIR:-/tmp}/dotfiles-ssh-config.XXXXXX")"
        cat "$macos_kex" "$src" > "$generated"
        src="$generated"
    fi
    if [[ "$CHECK_MODE" == "true" ]]; then
        install_file "$src" "$HOME/.ssh/config.dotfiles"
        if [[ ! -f "$HOME/.ssh/config" ]] || ! grep -q '^[[:space:]]*Include[[:space:]].*config\.dotfiles' "$HOME/.ssh/config"; then
            log_error "Missing Include for ~/.ssh/config.dotfiles in ~/.ssh/config"
            CHECK_FAILURES=$((CHECK_FAILURES + 1))
        fi
    elif [[ "$BACKUP_ONLY" == "true" ]]; then
        backup_file "$HOME/.ssh/config"
        install_file "$src" "$HOME/.ssh/config.dotfiles"
    elif [[ "$DRY_RUN" == "false" ]]; then
        mkdir -p "$HOME/.ssh"
        chmod 700 "$HOME/.ssh"
        install_file "$src" "$HOME/.ssh/config.dotfiles"
        chmod 600 "$HOME/.ssh/config.dotfiles"
        if [[ ! -f "$HOME/.ssh/config" ]] || ! grep -q '^[[:space:]]*Include[[:space:]].*config\.dotfiles' "$HOME/.ssh/config"; then
            backup_file "$HOME/.ssh/config"
            # Prepend: an Include after a Host block would only apply to that
            # host, and IgnoreUnknown must be parsed before any UseKeychain.
            {
                printf '# Shared dotfiles SSH defaults\nInclude ~/.ssh/config.dotfiles\n\n'
                [[ -f "$HOME/.ssh/config" ]] && cat "$HOME/.ssh/config"
            } > "$HOME/.ssh/config.tmp$$"
            mv "$HOME/.ssh/config.tmp$$" "$HOME/.ssh/config"
            chmod 600 "$HOME/.ssh/config"
            audit_action "prepend" "$DOTFILES_DIR/common/ssh/config" "$HOME/.ssh/config" "Include directive"
        fi
    else
        log_info "Would install shared SSH config -> ~/.ssh/config.dotfiles (Include'd from ~/.ssh/config)"
    fi
    if [[ -n "$generated" ]]; then
        rm -f "$generated"
    fi
}

# Restrict sshd to post-quantum hybrid key exchange. Arch only, and only where
# sshd exists and OpenSSH knows mlkem768x25519-sha256 (9.9+): an unknown
# algorithm would make sshd reject its whole config. A live install is checked
# with `sshd -t` and removed again if sshd rejects it.
install_sshd_pq_kex() {
    if ! is_arch_family || [[ "$MINIMAL_MODE" == "true" ]] || ! command -v sshd >/dev/null 2>&1; then
        return 0
    fi
    if ! ssh -Q kex 2>/dev/null | grep -qx 'mlkem768x25519-sha256'; then
        log_warning "OpenSSH lacks mlkem768x25519-sha256; skipping the sshd post-quantum key exchange drop-in"
        return 0
    fi

    local source="$DOTFILES_DIR/linux/arch/sshd/05-pq-kex.conf"
    local target="${DOTFILES_SSHD_KEX_DROPIN:-/etc/ssh/sshd_config.d/05-pq-kex.conf}"
    if [[ ! -d "$(dirname "$target")" ]]; then
        log_warning "$(dirname "$target") does not exist; skipping the sshd post-quantum key exchange drop-in"
        return 0
    fi

    local -a sudo_cmd=()
    [[ -w "$(dirname "$target")" ]] || sudo_cmd=("${SUDO_CMD[@]}")

    if state_only_mode; then
        install_file "$source" "$target"
    elif [[ "$DRY_RUN" == "true" ]]; then
        log_info "Would install${sudo_cmd[*]:+ (sudo)}: $source -> $target"
    elif cmp -s "$source" "$target"; then
        log_info "Up to date: $target"
    else
        log_step "Installing sshd post-quantum key exchange..."
        backup_file "$target"
        "${sudo_cmd[@]}" install -m 644 "$source" "$target"
        audit_action "copy" "$source" "$target" "sshd post-quantum key exchange"
        # A test target is not read by the running sshd: skip validation and reload.
        if [[ -z "${DOTFILES_SSHD_KEX_DROPIN:-}" ]]; then
            if ! "${sudo_cmd[@]}" sshd -t; then
                "${sudo_cmd[@]}" rm -f "$target"
                log_error "sshd -t rejected $target; removed it and left sshd unchanged"
                return 0
            fi
            if systemctl is-active --quiet sshd; then
                "${sudo_cmd[@]}" systemctl reload sshd
            fi
        fi
        log_success "Installed $source -> $target"
    fi
}

# Superlogical Rex, Arch only: its signed pacman repository, the rex package, and
# a personal server for this account that starts at boot. The signing key is
# vendored in linux/arch/rex/ and pinned here; pacman checks the repository
# database and every package against it.
REX_KEY_FINGERPRINT="E28636AC71905C6DDE40C1EDFAA6B80F641307A7"

rex_key_trusted() {
    # pacman's keyring is world-readable; a locally signed key has full validity
    gpg --homedir /etc/pacman.d/gnupg --no-auto-check-trustdb --batch --with-colons \
        --list-keys "$REX_KEY_FINGERPRINT" 2>/dev/null \
        | awk -F: '$1 == "pub" && ($2 == "f" || $2 == "u") { found = 1 } END { exit !found }'
}

rex_server_at_boot() {
    systemctl --user is-enabled --quiet rex.socket 2>/dev/null \
        && [[ "$(loginctl show-user "$(id -un)" --property=Linger --value 2>/dev/null)" == "yes" ]]
}

install_rex() {
    if ! is_arch_family || [[ "$MINIMAL_MODE" == "true" ]]; then
        return 0
    fi

    local key="$DOTFILES_DIR/linux/arch/rex/rex.asc"
    local source="$DOTFILES_DIR/linux/arch/rex/rex.conf"
    # Tests point this at a scratch directory, and the keyring and package are left alone
    local etc="${DOTFILES_REX_PACMAN_ETC:-/etc}"
    local real_system=true
    [[ -z "${DOTFILES_REX_PACMAN_ETC:-}" ]] || real_system=false
    local target="$etc/pacman.d/rex.conf"
    local pacman_conf="$etc/pacman.conf"
    local include="Include = $target"

    if [[ ! -f "$pacman_conf" || ! -d "$etc/pacman.d" ]]; then
        log_warning "$pacman_conf or $etc/pacman.d is missing; skipping Rex"
        return 0
    fi

    if state_only_mode; then
        install_file "$source" "$target"
        if [[ "$CHECK_MODE" == "true" ]]; then
            CHECKED_FILES=$((CHECKED_FILES + 1))
            if ! grep -qxF "$include" "$pacman_conf"; then
                log_error "Missing from $pacman_conf: $include"
                CHECK_FAILURES=$((CHECK_FAILURES + 1))
            fi
        else
            backup_file "$pacman_conf"
        fi
        return 0
    fi

    local -a sudo_cmd=()
    [[ -w "$etc/pacman.d" && -w "$pacman_conf" ]] || sudo_cmd=("${SUDO_CMD[@]}")
    local need_key=false need_package=false need_server=false
    if [[ "$real_system" == "true" ]] && ! rex_key_trusted; then
        need_key=true
    fi
    if [[ "$real_system" == "true" && "$INSTALL_PACKAGES" == "true" ]] && ! pacman -Q rex >/dev/null 2>&1; then
        need_package=true
    fi
    if ! rex_server_at_boot; then
        need_server=true
    fi

    if [[ "$DRY_RUN" == "true" ]]; then
        if [[ "$need_key" == "true" ]]; then
            log_info "Would add and locally sign the Rex signing key $REX_KEY_FINGERPRINT (sudo)"
        fi
        if ! cmp -s "$source" "$target"; then
            log_info "Would install${sudo_cmd[*]:+ (sudo)}: $source -> $target"
        fi
        if ! grep -qxF "$include" "$pacman_conf"; then
            log_info "Would append to $pacman_conf: $include"
        fi
        if [[ "$need_package" == "true" ]]; then
            log_info "Would run: sudo pacman -Syu --needed --noconfirm rex"
        fi
        if [[ "$need_server" == "true" ]]; then
            log_info "Would run: rex server install"
        fi
        return 0
    fi

    log_step "Installing the Rex server..."
    if [[ "$need_key" == "true" ]]; then
        if ! gpg --show-keys --with-colons "$key" 2>/dev/null | grep -q ":$REX_KEY_FINGERPRINT:"; then
            log_error "$key is not the pinned Rex key $REX_KEY_FINGERPRINT; skipping Rex"
            return 0
        fi
        if ! "${SUDO_CMD[@]}" pacman-key --add "$key" \
            || ! "${SUDO_CMD[@]}" pacman-key --lsign-key "$REX_KEY_FINGERPRINT"; then
            log_error "Could not trust the Rex signing key; skipping Rex"
            return 0
        fi
        audit_action "trust" "$key" "pacman keyring" "Rex signing key $REX_KEY_FINGERPRINT"
    fi

    if cmp -s "$source" "$target"; then
        log_info "Up to date: $target"
    else
        backup_file "$target"
        "${sudo_cmd[@]}" install -m 644 "$source" "$target"
        audit_action "copy" "$source" "$target" "Rex pacman repository"
        log_success "Installed $source -> $target"
    fi
    if ! grep -qxF "$include" "$pacman_conf"; then
        backup_file "$pacman_conf"
        printf '%s\n' "$include" | "${sudo_cmd[@]}" tee -a "$pacman_conf" >/dev/null
        audit_action "append" "" "$pacman_conf" "$include"
        log_success "Added to $pacman_conf: $include"
    fi

    # Arch doesn't support partial upgrades, so syncing the new repository
    # comes with a full upgrade. Later Rex updates arrive with system updates.
    if [[ "$need_package" == "true" ]]; then
        log_step "Installing rex with a full system upgrade..."
        "${SUDO_CMD[@]}" pacman -Syu --needed --noconfirm rex \
            || log_warning "Failed to install rex"
    fi

    if ! command -v rex >/dev/null 2>&1; then
        log_info "rex is not installed; skipping the Rex server"
        return 0
    fi
    if [[ "$need_server" == "false" ]]; then
        log_info "Rex server already starts at boot"
        return 0
    fi
    # The server runs under the systemd user manager, which needs a login session
    if [[ -z "${XDG_RUNTIME_DIR:-}" ]] || ! command -v systemctl >/dev/null 2>&1; then
        log_info "No systemd user session; run 'rex server install' after logging in"
        return 0
    fi
    # Enables rex.socket and lingering, so the server starts at boot
    if rex server install; then
        audit_action "enable" "" "rex.socket" "rex server install, with lingering"
        log_success "Rex server enabled: rex.socket starts it at boot"
    else
        log_warning "rex server install failed; run it by hand"
    fi
}

# Install shell functions
install_shell_functions() {
    log_step "Installing shell functions..."

    if state_only_mode; then
        for func_file in "$DOTFILES_DIR/common/shell-functions/"*.sh; do
            if [[ -f "$func_file" ]]; then
                install_file "$func_file" "$HOME/.config/shell-functions/$(basename "$func_file")"
            fi
        done
    elif [[ "$DRY_RUN" == "false" ]]; then
        mkdir -p "$HOME/.config/shell-functions"
        for func_file in "$DOTFILES_DIR/common/shell-functions/"*.sh; do
            if [[ -f "$func_file" ]]; then
                install_file "$func_file" "$HOME/.config/shell-functions/$(basename "$func_file")"
            fi
        done
    else
        for func_file in "$DOTFILES_DIR/common/shell-functions/"*.sh; do
            if [[ -f "$func_file" ]]; then
                log_info "Would copy: $func_file -> ~/.config/shell-functions/$(basename "$func_file")"
            fi
        done
    fi

    # GUI sudo askpass helper at a stable path (sudo.sh points SUDO_ASKPASS here, except on macOS)
    if [[ "$MINIMAL_MODE" == "true" ]]; then
        log_info "Minimal mode: skipping sudo-askpass helper"
    elif state_only_mode; then
        install_file "$DOTFILES_DIR/scripts/sudo-askpass.sh" "$HOME/.local/bin/sudo-askpass"
    elif [[ "$DRY_RUN" == "false" ]]; then
        install_file "$DOTFILES_DIR/scripts/sudo-askpass.sh" "$HOME/.local/bin/sudo-askpass"
        chmod +x "$HOME/.local/bin/sudo-askpass"
    else
        log_info "Would copy: scripts/sudo-askpass.sh -> ~/.local/bin/sudo-askpass"
    fi
}

# Kitty watches its config files, but install_file replaces them one at a time.
# Force one final reload after the complete config and theme set is present.
reload_running_kitty() {
    if [[ "$DRY_RUN" == "true" ]] || state_only_mode; then
        return 0
    fi

    local kitty_pid="${KITTY_PID:-}"
    [[ "$kitty_pid" =~ ^[0-9]+$ ]] || return 0

    # A stale KITTY_PID (tmux outliving kitty) could point at a reused PID;
    # SIGUSR1's default disposition would terminate that process.
    case "$(ps -p "$kitty_pid" -o comm= 2>/dev/null)" in
        *kitty*) ;;
        *) return 0 ;;
    esac

    if kill -USR1 "$kitty_pid" 2>/dev/null; then
        log_success "Reloaded Kitty configuration"
    else
        log_warning "Could not reload Kitty process $kitty_pid; press Ctrl+Shift+F5 in Kitty"
    fi
}

# Install terminal configuration
install_terminal_config() {
    log_step "Installing terminal configuration..."

    # Kitty config based on OS (using hard copies for kitty to work properly)
    if [[ "$DRY_RUN" == "false" ]] && ! state_only_mode; then
        audit_action "mkdir" "" "$HOME/.config/kitty" "ensure kitty config directory"
    fi
    
    if [[ "$DRY_RUN" == "false" ]] || state_only_mode; then
        if [[ "$OS" == "macos" ]]; then
            install_file "$DOTFILES_DIR/darwin/ssh_dock.py" "$HOME/.config/kitty/ssh_dock.py"
            install_file "$DOTFILES_DIR/darwin/kitty.conf" "$HOME/.config/kitty/kitty.conf"
        else
            install_file "$DOTFILES_DIR/linux/common/kitty.conf" "$HOME/.config/kitty/kitty.conf"
        fi

        # Copy themes
        for theme_file in "$DOTFILES_DIR/common/themes/"*.conf; do
            if [[ -f "$theme_file" ]]; then
                if is_arch_family \
                    && [[ -f "$DOTFILES_DIR/linux/arch/.config/kitty/$(basename "$theme_file")" ]]; then
                    continue
                fi
                install_file "$theme_file" "$HOME/.config/kitty/$(basename "$theme_file")"
            fi
        done

        # Arch-specific theme overrides (e.g. personal-pink plum background)
        if is_arch_family; then
            for theme_file in "$DOTFILES_DIR/linux/arch/.config/kitty/"*.conf; do
                [[ -f "$theme_file" ]] || continue
                install_file "$theme_file" "$HOME/.config/kitty/$(basename "$theme_file")"
            done
        fi

        reload_running_kitty
    else
        if [[ "$OS" == "macos" ]]; then
            log_info "Would copy: darwin/kitty.conf -> ~/.config/kitty/kitty.conf"
            log_info "Would copy: darwin/ssh_dock.py -> ~/.config/kitty/ssh_dock.py"
        else
            log_info "Would copy: linux/common/kitty.conf -> ~/.config/kitty/kitty.conf"
        fi
        log_info "Would copy kitty themes to ~/.config/kitty/"
        if is_arch_family; then
            log_info "Would apply Arch kitty overrides from linux/arch/.config/kitty/ to ~/.config/kitty/"
        fi
    fi

    # htop config
    install_file "$DOTFILES_DIR/common/htop/htoprc" "$HOME/.config/htop/htoprc"
}

# Install Linux desktop configurations (sway, waybar, gtk, rofi, mako, ...)
# Copies everything under linux/arch/.config/ into ~/.config/ preserving
# relative paths, so new tool configs are picked up without listing them here.
desktop_config_files() {
    local desktop_root="$DOTFILES_DIR/linux/arch/.config"
    local rel

    if [[ "$(git -C "$DOTFILES_DIR" rev-parse --show-toplevel 2>/dev/null)" == "$(cd "$DOTFILES_DIR" && pwd -P)" ]]; then
        while IFS= read -r -d '' rel; do
            printf '%s\0' "$DOTFILES_DIR/$rel"
        done < <(git -C "$DOTFILES_DIR" ls-files -z -- linux/arch/.config)
    else
        find "$desktop_root" -type f \
            ! -path '*/__pycache__/*' \
            ! -name '*.pyc' \
            -print0 \
            | sort -z
    fi
}

install_desktop_configs() {
    if ! is_arch_family || [[ "$MINIMAL_MODE" == "true" ]]; then
        return 0
    fi

    log_step "Installing Arch desktop configurations..."

    local desktop_root="$DOTFILES_DIR/linux/arch/.config"
    local src rel
    while IFS= read -r -d '' src; do
        rel="${src#"$desktop_root"/}"
        # kitty files are applied as theme overlays by install_terminal_config
        [[ "$rel" == kitty/* ]] && continue
        install_file "$src" "$HOME/.config/$rel"
    done < <(desktop_config_files)
}

# SwayFX exits on NVIDIA unless started with --unsupported-gpu. SDDM runs plain
# `sway` through the login shell, before any user PATH setup, so the wrapper goes
# in /usr/local/bin, which /etc/profile puts ahead of /usr/bin for every shell.
install_sway_wrapper() {
    if ! is_arch_family || [[ "$MINIMAL_MODE" == "true" ]]; then
        return 0
    fi

    local source="$DOTFILES_DIR/linux/arch/bin/sway"
    local target="${DOTFILES_SWAY_WRAPPER:-/usr/local/bin/sway}"
    local -a sudo_cmd=()
    [[ -w "$(dirname "$target")" ]] || sudo_cmd=("${SUDO_CMD[@]}")

    if state_only_mode; then
        install_file "$source" "$target"
    elif [[ "$DRY_RUN" == "true" ]]; then
        log_info "Would install${sudo_cmd[*]:+ (sudo)}: $source -> $target"
    elif cmp -s "$source" "$target" && [[ -x "$target" ]]; then
        log_info "Up to date: $target"
    else
        "${sudo_cmd[@]}" install -m 755 "$source" "$target"
        log_success "Installed $source -> $target"
    fi
}

firefox_default_profile() {
    local firefox_root="$HOME/.mozilla/firefox"
    local profiles_ini="$firefox_root/profiles.ini"
    [[ -f "$profiles_ini" ]] || return 1

    local section=""
    local install_default=""
    local profile_path=""
    local profile_relative="1"
    local profile_default="0"
    local fallback_path=""
    local fallback_relative="1"
    local profile_count=0
    local first_profile_path=""
    local first_profile_relative="1"
    local line=""

    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        if [[ "$line" == \[*\] ]]; then
            if [[ "$section" == Profile* && "$profile_default" == "1" && -n "$profile_path" && -z "$fallback_path" ]]; then
                fallback_path="$profile_path"
                fallback_relative="$profile_relative"
            fi
            section="${line#[}"
            section="${section%]}"
            profile_path=""
            profile_relative="1"
            profile_default="0"
            continue
        fi

        case "$section:$line" in
            Install*:Default=*)
                install_default="${line#*=}"
                ;;
            Profile*:Path=*)
                profile_path="${line#*=}"
                profile_count=$((profile_count + 1))
                if [[ -z "$first_profile_path" ]]; then
                    first_profile_path="$profile_path"
                fi
                ;;
            Profile*:IsRelative=*)
                profile_relative="${line#*=}"
                if [[ "$profile_count" -eq 1 ]]; then
                    first_profile_relative="$profile_relative"
                fi
                ;;
            Profile*:Default=*)
                profile_default="${line#*=}"
                ;;
        esac
    done < "$profiles_ini"

    if [[ "$section" == Profile* && "$profile_default" == "1" && -n "$profile_path" && -z "$fallback_path" ]]; then
        fallback_path="$profile_path"
        fallback_relative="$profile_relative"
    fi

    local selected=""
    local relative="1"
    if [[ -n "$install_default" ]]; then
        selected="$install_default"
    elif [[ -n "$fallback_path" ]]; then
        selected="$fallback_path"
        relative="$fallback_relative"
    elif [[ "$profile_count" -eq 1 && -n "$first_profile_path" ]]; then
        # Legacy single-profile profiles.ini: no [Install] section and no
        # Default=1 flag; Firefox itself treats the lone profile as default.
        selected="$first_profile_path"
        relative="$first_profile_relative"
    else
        return 1
    fi

    local resolved="$selected"
    if [[ "$relative" != "0" && "$selected" != /* ]]; then
        resolved="$firefox_root/$selected"
    fi

    if [[ ! -d "$resolved" && -n "$fallback_path" && "$selected" != "$fallback_path" ]]; then
        selected="$fallback_path"
        resolved="$selected"
        if [[ "$fallback_relative" != "0" && "$selected" != /* ]]; then
            resolved="$firefox_root/$selected"
        fi
    fi

    [[ -d "$resolved" ]] || return 1
    printf '%s\n' "$resolved"
}

install_firefox_config() {
    if ! is_arch_family || [[ "$MINIMAL_MODE" == "true" ]]; then
        return 0
    fi

    local profile=""
    if ! profile="$(firefox_default_profile)"; then
        if [[ "$CHECK_MODE" == "true" ]]; then
            log_error "Firefox profile not found; launch Firefox once, then rerun the installer"
            CHECK_FAILURES=$((CHECK_FAILURES + 1))
        else
            log_warning "Firefox profile not found; launch Firefox once, then rerun the installer"
        fi
        return 0
    fi

    log_step "Installing Firefox profile theme..."
    local firefox_src="$DOTFILES_DIR/linux/arch/firefox"
    install_file "$firefox_src/user.js" "$profile/user.js"
    install_file "$firefox_src/chrome/userChrome.css" "$profile/chrome/userChrome.css"
    install_file "$firefox_src/chrome/userContent.css" "$profile/chrome/userContent.css"
}

# Compile CoC.nvim after plugin installation (shared by vim + nvim paths)
compile_coc_nvim() {
    if [[ ! -d "$HOME/.vim/plugged/coc.nvim" ]]; then
        if grep -q "coc.nvim" "$HOME/.vim/plugins.vim" 2>/dev/null; then
            log_warning "coc.nvim requested by plugins.vim but not installed; run :PlugInstall manually"
        fi
        return 0
    fi

    if [[ ! -f "$HOME/.vim/plugged/coc.nvim/package.json" ]]; then
        log_warning "coc.nvim present but incomplete (no package.json); rerun :PlugInstall"
        return 0
    fi

    log_step "Compiling CoC.nvim..."
    if ! command -v npm >/dev/null 2>&1; then
        log_warning "npm not found. CoC.nvim needs manual compilation: cd ~/.vim/plugged/coc.nvim && npm install"
        return 0
    fi

    # The subshell is the if-condition so a build failure cannot trip set -e
    if (
        cd "$HOME/.vim/plugged/coc.nvim" || exit 0

        if [[ -f package-lock.json || -f npm-shrinkwrap.json ]]; then
            npm ci
        else
            npm install
        fi
    ); then
        log_success "CoC.nvim compiled successfully"
    else
        log_warning "CoC.nvim compilation failed. Retry manually: cd ~/.vim/plugged/coc.nvim && npm install"
    fi
}

# Vim ignores ~/.vim/vimrc whenever ~/.vimrc exists, so a stale ~/.vimrc
# silently loads a different config than Neovim. Back it up and remove it.
retire_legacy_vimrc() {
    local legacy="$HOME/.vimrc"
    [[ -e "$legacy" || -L "$legacy" ]] || return 0

    if [[ "$CHECK_MODE" == "true" ]]; then
        CHECKED_FILES=$((CHECKED_FILES + 1))
        log_error "Legacy file shadows ~/.vim/vimrc: $legacy"
        CHECK_FAILURES=$((CHECK_FAILURES + 1))
        return 0
    fi
    if [[ "$BACKUP_ONLY" == "true" ]]; then
        backup_file "$legacy"
        return 0
    fi
    if [[ "$DRY_RUN" == "true" ]]; then
        log_info "Would back up and remove: $legacy (shadows ~/.vim/vimrc)"
        return 0
    fi

    backup_file "$legacy"
    rm -f "$legacy"
    audit_action "remove" "" "$legacy" "legacy ~/.vimrc shadowed ~/.vim/vimrc"
    log_warning "Removed $legacy (backed up); Vim now loads ~/.vim/vimrc"
}

# Install vim + nvim configuration
install_vim_config() {
    log_step "Installing vim configuration..."

    if [[ "$DRY_RUN" == "false" ]] && ! state_only_mode; then
        mkdir -p "$HOME/.vim/settings"
    fi

    # ~/.vim/vimrc is the only Vim entry point (Neovim loads it via init.vim).
    retire_legacy_vimrc

    # install_file handles dry-run logging itself
    install_file "$DOTFILES_DIR/.vim/vimrc" "$HOME/.vim/vimrc"
    install_file "$DOTFILES_DIR/.vim/plugins.vim" "$HOME/.vim/plugins.vim"
    install_file "$DOTFILES_DIR/.vim/mappings.vim" "$HOME/.vim/mappings.vim"
    install_file "$DOTFILES_DIR/.vim/settings.vim" "$HOME/.vim/settings.vim"
    install_file "$DOTFILES_DIR/.vim/coc-settings.json" "$HOME/.vim/coc-settings.json"

    for settings_file in "$DOTFILES_DIR/.vim/settings/"*.vim; do
        if [[ -f "$settings_file" ]]; then
            install_file "$settings_file" "$HOME/.vim/settings/$(basename "$settings_file")"
        fi
    done

    # Platform theme overlay: personal-pink on Arch (as in kitty), stock Mocha
    # on macOS. Other platforms have none.
    local theme_overlay=""
    if is_arch_family; then
        theme_overlay="$DOTFILES_DIR/linux/arch/.vim/settings/theme-overlay.vim"
    elif [[ "$OS" == "macos" ]]; then
        theme_overlay="$DOTFILES_DIR/darwin/.vim/settings/theme-overlay.vim"
    fi
    if [[ -n "$theme_overlay" ]]; then
        install_file "$theme_overlay" "$HOME/.vim/settings/theme-overlay.vim"
    fi

    if state_only_mode; then
        return 0
    fi

    if [[ "$MINIMAL_MODE" == "true" ]]; then
        log_info "Minimal mode: skipping vim plugin installation"
        return 0
    fi

    # Install vim plugins. When nvim is present the neovim step handles this
    # (same ~/.vim/plugged); headless plain vim needs a pty to run vim-plug.
    if command -v nvim >/dev/null 2>&1; then
        log_info "nvim present; plugins are installed by the neovim step"
    elif command -v vim >/dev/null 2>&1; then
        log_step "Installing vim plugins..."
        if [[ "$DRY_RUN" == "false" ]]; then
            seed_vim_plug
            # vim-plug needs a real terminal: ex mode (-e/-es) aborts with E31
            # and installs nothing, so allocate a pty via script(1).
            # GIT_CONFIG_GLOBAL=/dev/null: see the neovim step; anonymous HTTPS clones
            if command -v script >/dev/null 2>&1; then
                GIT_CONFIG_GLOBAL=/dev/null run_vim_in_pty vim -N -u "$HOME/.vim/vimrc" -c 'PlugInstall --sync' -c 'qa!' \
                    || log_warning "vim plugin install failed; run :PlugInstall manually"
            else
                GIT_CONFIG_GLOBAL=/dev/null vim -e -N -u "$HOME/.vim/vimrc" --not-a-term -c 'PlugInstall --sync' -c 'qa!' </dev/null \
                    || log_warning "vim plugin install failed; run :PlugInstall manually"
            fi
            report_plug_count
            compile_coc_nvim
        else
            log_info "Would install vim plugins and compile CoC.nvim"
        fi
    fi
}

# Schedule weekly vim plugin updates: systemd user timer on Linux, launchd
# agent on macOS. The update script itself is shared by both.
install_vim_update_schedule() {
    log_step "Installing vim plugin update schedule..."

    if [[ "$MINIMAL_MODE" == "true" ]]; then
        log_info "Minimal mode: skipping vim plugin update schedule"
        return 0
    fi

    if [[ "$DRY_RUN" == "true" ]]; then
        log_info "Would copy: scripts/vim-plug-update.sh -> ~/.local/bin/vim-plug-update"
        if [[ "$OS" == "macos" ]]; then
            log_info "Would copy: darwin/launchd/com.woud420.vim-plug-update.plist -> ~/Library/LaunchAgents/"
        elif command -v systemctl >/dev/null 2>&1; then
            log_info "Would copy: linux/common/systemd/vim-plug-update.{service,timer} -> ~/.config/systemd/user/"
        fi
        return 0
    fi

    install_file "$DOTFILES_DIR/scripts/vim-plug-update.sh" "$HOME/.local/bin/vim-plug-update"

    if [[ "$OS" == "macos" ]]; then
        install_file "$DOTFILES_DIR/darwin/launchd/com.woud420.vim-plug-update.plist" \
            "$HOME/Library/LaunchAgents/com.woud420.vim-plug-update.plist"
    elif command -v systemctl >/dev/null 2>&1; then
        install_file "$DOTFILES_DIR/linux/common/systemd/vim-plug-update.service" \
            "$HOME/.config/systemd/user/vim-plug-update.service"
        install_file "$DOTFILES_DIR/linux/common/systemd/vim-plug-update.timer" \
            "$HOME/.config/systemd/user/vim-plug-update.timer"
    else
        log_info "No systemd; skipping vim plugin update timer"
    fi

    if state_only_mode; then
        return 0
    fi

    chmod +x "$HOME/.local/bin/vim-plug-update"

    if [[ "$OS" == "macos" ]]; then
        # bootstrap fails harmlessly if the agent is already loaded
        launchctl bootstrap "gui/$(id -u)" \
            "$HOME/Library/LaunchAgents/com.woud420.vim-plug-update.plist" 2>/dev/null \
            || launchctl kickstart "gui/$(id -u)/com.woud420.vim-plug-update" >/dev/null 2>&1 \
            || true
        log_success "launchd agent installed: com.woud420.vim-plug-update (weekly)"
    elif command -v systemctl >/dev/null 2>&1; then
        # Enable via the wants symlink so this works without a reachable user
        # manager (containers, SSH without lingering); best-effort activation.
        mkdir -p "$HOME/.config/systemd/user/timers.target.wants"
        ln -sf ../vim-plug-update.timer \
            "$HOME/.config/systemd/user/timers.target.wants/vim-plug-update.timer"
        if [[ -n "${XDG_RUNTIME_DIR:-}" ]]; then
            systemctl --user daemon-reload 2>/dev/null || true
            systemctl --user start vim-plug-update.timer 2>/dev/null || true
        fi
        log_success "systemd user timer installed: vim-plug-update.timer (weekly)"
    fi
}

# Download vim-plug atomically; a partial file would otherwise block both this
# pre-seed and the vimrc's own bootstrap forever.
seed_vim_plug() {
    if [[ ! -s "$HOME/.vim/autoload/plug.vim" ]]; then
        rm -f "$HOME/.vim/autoload/plug.vim"
        mkdir -p "$HOME/.vim/autoload"
        local tmp="$HOME/.vim/autoload/.plug.vim.tmp$$"
        if curl -fsLo "$tmp" https://raw.githubusercontent.com/junegunn/vim-plug/master/plug.vim; then
            mv "$tmp" "$HOME/.vim/autoload/plug.vim"
        else
            rm -f "$tmp"
            log_warning "could not download vim-plug"
        fi
    fi
}

# Run an editor under a pty. BSD/macOS script(1) takes the command as args;
# util-linux script(1) needs -c with a single string.
run_vim_in_pty() {
    if script --version >/dev/null 2>&1; then
        local cmd
        printf -v cmd '%q ' "$@"
        script -qec "$cmd" /dev/null </dev/null >/dev/null 2>&1
    else
        script -q /dev/null "$@" </dev/null >/dev/null 2>&1
    fi
}

# Compare installed plugin dirs against what plugins.vim declares.
report_plug_count() {
    local expected installed
    expected="$(grep -c "^[[:space:]]*Plug '" "$HOME/.vim/plugins.vim" 2>/dev/null || echo 0)"
    # shellcheck disable=SC2012
    installed="$(ls -1 "$HOME/.vim/plugged" 2>/dev/null | wc -l | tr -d ' ')"
    if [[ "$installed" -ge "$expected" && "$expected" -gt 0 ]]; then
        log_success "vim plugins installed ($installed/$expected)"
    else
        log_warning "only $installed of $expected vim plugins installed; run :PlugInstall manually"
    fi
}

# Install neovim configuration
install_neovim_config() {
    log_step "Installing neovim configuration..."

    if state_only_mode; then
        install_file "$DOTFILES_DIR/common/nvim/init.vim" "$HOME/.config/nvim/init.vim"
        install_file "$DOTFILES_DIR/.vim/coc-settings.json" "$HOME/.config/nvim/coc-settings.json"
        return 0
    elif [[ "$DRY_RUN" == "false" ]]; then
        mkdir -p "$HOME/.config/nvim"

        backup_file "$HOME/.config/nvim/init.vim"
        backup_file "$HOME/.config/nvim/coc-settings.json"

        install_file "$DOTFILES_DIR/common/nvim/init.vim" "$HOME/.config/nvim/init.vim"
        install_file "$DOTFILES_DIR/.vim/coc-settings.json" "$HOME/.config/nvim/coc-settings.json"
    else
        log_info "Would copy: common/nvim/init.vim -> ~/.config/nvim/init.vim"
        log_info "Would copy: .vim/coc-settings.json -> ~/.config/nvim/coc-settings.json"
        if [[ "$MINIMAL_MODE" == "false" ]]; then
            log_info "Would install neovim plugins and compile CoC.nvim"
        fi
        return
    fi

    if [[ "$MINIMAL_MODE" == "true" ]]; then
        log_info "Minimal mode: skipping neovim plugin installation"
        return 0
    fi

    if command -v nvim >/dev/null 2>&1; then
        log_step "Installing neovim plugins..."
        seed_vim_plug
        # --sync waits for the clones; %print echoes vim-plug's result buffer so a
        # failed clone (network, git config, build hook) is visible in the log.
        # GIT_CONFIG_GLOBAL=/dev/null: the deployed ~/.gitconfig rewrites GitHub
        # URLs to SSH, which needs a key; public plugin clones work anonymously
        # over HTTPS, so a fresh machine or CI runner can bootstrap without one.
        GIT_CONFIG_GLOBAL=/dev/null nvim --headless -c 'PlugInstall --sync' -c '%print' -c 'qa!' </dev/null \
            || log_warning "nvim plugin install failed; run :PlugInstall manually"
        report_plug_count

        compile_coc_nvim
    else
        log_warning "nvim not found. Skipping neovim plugin installation."
    fi
}

# Install optional tools
install_optional_tools() {
    if state_only_mode; then
        return 0
    fi

    if [[ "$MINIMAL_MODE" == "true" ]]; then
        log_info "Minimal mode: Skipping optional tools"
        return
    fi

    log_step "Installing optional tools..."

    # FZF
    if ! command -v fzf >/dev/null 2>&1 && [[ ! -d "$HOME/.fzf" ]]; then
        log_info "Installing fzf..."
        if [[ "$DRY_RUN" == "false" ]]; then
            if git clone --depth 1 https://github.com/junegunn/fzf.git ~/.fzf; then
                ~/.fzf/install --bin --no-update-rc --no-key-bindings --no-completion || log_warning "fzf install script failed"
            else
                log_warning "fzf clone failed; skipping"
            fi
        else
            log_info "Would install fzf"
        fi
    fi

    # mise: fall back to the upstream installer where distro repos lack it (Debian/Fedora)
    if [[ "$OS" == "linux" && "$INSTALL_PACKAGES" == "true" ]] \
        && ! command -v mise >/dev/null 2>&1 && [[ ! -x "$HOME/.local/bin/mise" ]]; then
        install_mise_fallback
    fi
}

install_mise_fallback() {
    if [[ "$DRY_RUN" == "true" ]]; then
        log_info "Would install mise to ~/.local/bin/mise with the upstream installer (https://mise.run)"
        return 0
    fi

    log_info "Installing mise to ~/.local/bin/mise..."
    local script
    if ! script="$(mktemp "${TMPDIR:-/tmp}/mise-install.XXXXXX")"; then
        log_warning "Could not create a temporary file; skipping mise"
        return 0
    fi
    if curl -fsSL https://mise.run -o "$script" \
        && MISE_INSTALL_PATH="$HOME/.local/bin/mise" sh "$script"; then
        log_success "Installed mise to ~/.local/bin/mise"
    else
        log_warning "mise install failed; see https://mise.jdx.dev/installing-mise.html"
    fi
    rm -f "$script"
}

# Only rtk-ai/rtk has `rtk gain`; --help avoids opening its history database
is_rtk_ai() {
    local help
    command -v rtk >/dev/null 2>&1 && help="$(rtk gain --help 2>/dev/null)" &&
        [[ "$help" == *"Usage: rtk gain "* ]]
}

# Shared instructions plus this machine's notes, written for each installed assistant
install_ai_context() {
    if [[ "$MINIMAL_MODE" == "true" ]]; then
        log_info "Minimal mode: skipping AI context files"
        return 0
    fi
    log_step "Installing AI context files..."

    local shared="$DOTFILES_DIR/common/ai-context/AGENTS.md"
    [[ -f "$shared" ]] || return 0
    local machine=""
    case "$DISTRO" in
        arch) machine="$DOTFILES_DIR/linux/arch/ai-context/machine.md" ;;
        macos) machine="$DOTFILES_DIR/darwin/ai-context/machine.md" ;;
        *) if [[ "$OS" == "linux" ]]; then machine="$DOTFILES_DIR/linux/common/ai-context/machine.md"; fi ;;
    esac

    # rtk init leaves a file alone when its reference line is already present
    local have_rtk=false
    if is_rtk_ai; then
        have_rtk=true
    fi

    local agent target ref generated
    for agent in claude codex; do
        command -v "$agent" >/dev/null 2>&1 || continue
        if [[ "$agent" == "codex" ]]; then
            target="$HOME/.codex/AGENTS.md"; ref="@$HOME/.codex/RTK.md"
        else
            target="$HOME/.claude/CLAUDE.md"; ref="@RTK.md"
        fi
        generated="$(mktemp "${TMPDIR:-/tmp}/dotfiles-agent-context.XXXXXX")"
        {
            if [[ "$have_rtk" == "true" ]]; then
                printf '%s\n\n' "$ref"
            fi
            cat "$shared"
            if [[ -n "$machine" && -f "$machine" ]]; then
                printf '\n'
                cat "$machine"
            fi
        } > "$generated"
        install_file "$generated" "$target"
        rm -f "$generated"
    done
}

# Register rtk with each installed assistant; `rtk init` is idempotent
setup_rtk() {
    [[ "$MINIMAL_MODE" == "true" ]] && return 0
    command -v rtk >/dev/null 2>&1 || return 0
    if ! is_rtk_ai; then
        log_warning "rtk on PATH is not rtk-ai/rtk; skipping rtk setup"
        return 0
    fi

    log_step "Setting up rtk..."
    local agent flag show_flag status
    for agent in claude codex; do
        command -v "$agent" >/dev/null 2>&1 || continue
        if [[ "$agent" == "codex" ]]; then
            flag="--codex"; show_flag="--codex"
        else
            flag="--auto-patch"; show_flag=""
        fi
        if [[ "$CHECK_MODE" == "true" ]]; then
            CHECKED_FILES=$((CHECKED_FILES + 1))
            # shellcheck disable=SC2086
            status="$(rtk init --show -g $show_flag 2>&1)"
            if grep -E '^\[[^]]*\] (Hook|RTK\.md|Global|settings\.json)' <<<"$status" | grep -qv '^\[ok\]'; then
                log_error "rtk is not fully set up for $agent (see: rtk init --show -g $show_flag)"
                CHECK_FAILURES=$((CHECK_FAILURES + 1))
            fi
        elif [[ "$DRY_RUN" == "true" ]]; then
            log_info "Would run: rtk init -g $flag --no-trust-filters"
        elif [[ "$BACKUP_ONLY" != "true" ]]; then
            if rtk init -g "$flag" --no-trust-filters </dev/null >/dev/null 2>&1; then
                log_success "rtk set up for $agent"
            else
                log_warning "rtk init failed for $agent; run: rtk init -g $flag"
            fi
        fi
    done
}

# Run after RTK registers its hook so the managed label is restored in place.
setup_agent_hooks() {
    [[ "$MINIMAL_MODE" == "false" ]] || return 0
    local codex_dir="${CODEX_HOME:-$HOME/.codex}"
    local review="$DOTFILES_DIR/private/skills/session-review/scripts/install_end_hook.py"
    local hosts=(codex) host
    if command -v claude >/dev/null 2>&1; then hosts+=(claude); fi
    if [[ "$DRY_RUN" == "true" ]]; then
        log_info "Would restore agent hooks and Git AI hook format"
        return 0
    fi
    if [[ "$CHECK_MODE" == "true" ]]; then
        set -- --check
    else
        backup_file "$codex_dir/hooks.json"
        backup_file "$HOME/.git-ai/config.json"
    fi
    if [[ "$BACKUP_ONLY" == "false" ]]; then
        python3 -B "$DOTFILES_DIR/scripts/configure-codex-hooks.py" "$@" || return 1
    fi
    if [[ "${DOTFILES_SKIP_PRIVATE_SKILLS:-0}" != "1" && -f "$review" ]]; then
        for host in "${hosts[@]}"; do
            if [[ "$host" == "claude" ]]; then
                backup_file "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
            fi
            if [[ "$BACKUP_ONLY" == "false" ]]; then
                CLAUDE_CONFIG_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}" python3 -B "$review" --host "$host" "$@" || return 1
            fi
        done
    fi
}

private_skill_dirs() {
    local manifest="$1"
    shift
    # -B: no bytecode written under HOME, even on --dry-run
    python3 -B - "$manifest" "$@" <<'PY'
import json
import sys
from pathlib import Path, PurePosixPath

with open(sys.argv[1], encoding="utf-8") as handle:
    manifest = json.load(handle)

seen = set()
for skill in manifest.get("skills", []):
    path = PurePosixPath(skill.get("path", ""))
    if path.is_absolute() or ".." in path.parts or path.name != "SKILL.md" or len(path.parts) < 2:
        raise SystemExit(f"invalid skill path in manifest: {path}")
    installed_candidate = skill.get("status") == "candidate" and any(
        (Path(target) / str(path.parent)).is_dir() for target in sys.argv[2:]
    )
    if skill.get("status") not in {"active", "maintenance"} and not installed_candidate:
        continue
    source = Path(sys.argv[1]).parent / str(path)
    if not source.is_file() or source.is_symlink():
        raise SystemExit(f"selected skill path is missing or not a regular file: {path}")
    directory = str(path.parent)
    if directory not in seen:
        print(directory)
        seen.add(directory)
PY
}

prepare_private_skills_source() {
    local source="$DOTFILES_DIR/private/skills"

    if [[ "${DOTFILES_SKIP_PRIVATE_SKILLS:-0}" == "1" ]]; then
        log_info "Skipping private agent skills"
        return 1
    fi

    if [[ -e "$source/.git" && -f "$source/manifest.json" ]]; then
        return 0
    fi

    if [[ -n "${CI:-}" ]]; then
        log_info "Private skills submodule is unavailable in public CI; skipping"
        return 1
    fi

    if [[ "$DRY_RUN" == "true" ]]; then
        log_info "Would initialize private/skills to select the skills to install"
        return 1
    fi

    if state_only_mode; then
        if [[ "$CHECK_MODE" == "true" ]]; then
            log_error "Private skills submodule is not initialized; run: git submodule update --init -- private/skills"
            CHECK_FAILURES=$((CHECK_FAILURES + 1))
        else
            log_warning "Private skills submodule is not initialized; private skills were not backed up"
        fi
        return 1
    fi

    log_step "Initializing private skills submodule..."
    if ! git -C "$DOTFILES_DIR" submodule update --init --checkout -- private/skills; then
        log_warning "Could not initialize private skills; verify GitHub SSH access to woud420/skills"
        return 1
    fi

    if [[ ! -e "$source/.git" || ! -f "$source/manifest.json" ]]; then
        log_warning "Private skills submodule initialized without a usable manifest"
        return 1
    fi

    return 0
}

install_private_skills() {
    if [[ "$MINIMAL_MODE" == "true" && "$PRESERVE_EXISTING" != "true" ]]; then
        log_info "Minimal mode: skipping private agent skills"
        return 0
    fi

    if ! prepare_private_skills_source; then
        if [[ "$PRESERVE_EXISTING" == "true" && "$DRY_RUN" != "true" && "${DOTFILES_SKIP_PRIVATE_SKILLS:-0}" != "1" && -z "${CI:-}" ]]; then
            log_error "Private skills could not be prepared; refusing a partial preserving install"
            return 1
        fi
        return 0
    fi

    if ! command -v python3 >/dev/null 2>&1; then
        if [[ "$CHECK_MODE" == "true" ]]; then
            log_error "python3 is required to read the private skills manifest"
            CHECK_FAILURES=$((CHECK_FAILURES + 1))
        else
            log_error "python3 is required to install private agent skills"
            return 1
        fi
        return 0
    fi

    local source="$DOTFILES_DIR/private/skills"
    local targets=("$@")
    if [[ "${#targets[@]}" -eq 0 ]]; then
        targets=("$HOME/.agents/skills")
        # Claude Code reads its own skills directory, not ~/.agents/skills
        if command -v claude >/dev/null 2>&1; then targets+=("${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills"); fi
    fi
    local selected=() expected=() skill_dirs skill_dir relative target parent file_list source_list
    file_list="$(mktemp)"
    source_list="$(mktemp)"
    # Validate every destination before updating any harness. Never follow a
    # directory symlink into another harness, checkout, or unmanaged location.
    for target in "${targets[@]}"; do
        local selection_targets=()
        [[ "$PRESERVE_EXISTING" != "true" ]] || selection_targets=("$target")
        if ! skill_dirs="$(private_skill_dirs "$source/manifest.json" "${selection_targets[@]}")"; then
            rm -f "$file_list" "$source_list"
            log_error "Private skills manifest is invalid"
            return 1
        fi
        selected=() expected=()
        while IFS= read -r skill_dir; do
            [[ -n "$skill_dir" ]] || continue
            selected+=("$skill_dir")
            expected+=("$skill_dir/SKILL.md")
        done <<< "$skill_dirs"
        [[ "${#selected[@]}" -gt 0 ]] || continue
        if ! git -C "$source" ls-files --error-unmatch -- "${expected[@]}" >/dev/null \
            || ! git -C "$source" ls-files -z -- "${selected[@]}" > "$source_list"; then
            rm -f "$file_list" "$source_list"
            log_error "Could not enumerate tracked private skill files"
            return 1
        fi
        while IFS= read -r -d '' relative; do
            if [[ -L "$source/$relative" || ! -f "$source/$relative" ]]; then
                rm -f "$file_list" "$source_list"
                log_error "Tracked skill file is missing or not regular: $relative"
                return 1
            fi
            parent="$(dirname "$target/$relative")"
            while [[ "$parent" != "$HOME" && "$parent" != "/" ]]; do
                if [[ -L "$parent" || ( -e "$parent" && ! -d "$parent" ) ]]; then
                    rm -f "$file_list" "$source_list"
                    log_error "Unsafe skill destination parent: $parent"
                    return 1
                fi
                parent="$(dirname "$parent")"
            done
            if [[ -d "$target/$relative" ]]; then
                rm -f "$file_list" "$source_list"
                log_error "Directory where a skill file is required: $target/$relative"
                return 1
            fi
            printf '%s\0%s\0' "$relative" "$target" >> "$file_list"
        done < "$source_list"
    done
    rm -f "$source_list"
    log_step "Installing selected private agent skills..."
    while IFS= read -r -d '' relative && IFS= read -r -d '' target; do
        if [[ "$CHECK_MODE" != "true" && "$BACKUP_ONLY" != "true" && -f "$target/$relative" && ! -L "$target/$relative" ]] \
            && cmp -s "$source/$relative" "$target/$relative" \
            && { [[ -x "$source/$relative" && -x "$target/$relative" ]] || [[ ! -x "$source/$relative" && ! -x "$target/$relative" ]]; }; then
            continue
        fi
        install_file "$source/$relative" "$target/$relative"
    done < "$file_list"
    rm -f "$file_list"
}

backup_local_overrides() {
    [[ "$BACKUP_ONLY" == "true" ]] || return 0

    local file
    for file in \
        "$HOME/.config/shell/local.sh" \
        "$HOME/.ssh/config"; do
        backup_file "$file"
    done
}

doctor_require_command() {
    local command="$1"
    if command -v "$command" >/dev/null 2>&1; then
        log_success "$command"
    else
        log_error "Missing command: $command"
        DOCTOR_FAILURES=$((DOCTOR_FAILURES + 1))
    fi
}

doctor_require_path() {
    local path="$1"
    local description="$2"
    if [[ -e "$path" ]]; then
        log_success "$description"
    else
        log_error "Missing $description: $path"
        DOCTOR_FAILURES=$((DOCTOR_FAILURES + 1))
    fi
}

doctor_optional_command() {
    local command="$1"
    if command -v "$command" >/dev/null 2>&1; then
        log_success "$command (optional)"
    else
        log_warning "Optional command not found: $command"
    fi
}

# Editor tooling the shared Vim/Neovim config calls into. Missing tools
# degrade silently (no tree-sitter parsers, failing format-on-save), so
# name what each one unlocks.
doctor_editor_tool() {
    local command="$1"
    local purpose="$2"
    if command -v "$command" >/dev/null 2>&1; then
        log_success "$command ($purpose)"
    else
        log_warning "Editor tool not found: $command ($purpose)"
    fi
}

run_doctor() {
    log_step "Checking runtime dependencies..."

    local command
    local common_commands=(bash git zsh kitty nvim rg fzf)
    for command in "${common_commands[@]}"; do
        doctor_require_command "$command"
    done

    doctor_editor_tool tree-sitter "builds nvim-treesitter parsers; pacman/brew: tree-sitter-cli"
    doctor_editor_tool ruff "ruff server for Python linting and format on save; pacman: ruff, brew: ruff"
    doctor_editor_tool clangd "coc-clangd for C and C++; macOS: Command Line Tools, pacman: clang"
    doctor_editor_tool shellcheck "shell diagnostics through coc-sh"
    doctor_optional_command bun
    doctor_optional_command mise
    doctor_optional_command rtk
    if [[ -e "$HOME/.vimrc" || -L "$HOME/.vimrc" ]]; then
        log_warning "~/.vimrc exists and shadows ~/.vim/vimrc; ./install.sh backs it up and removes it"
    fi

    if is_arch_family; then
        local desktop_commands=(
            sway swayidle swaylock cmatrix waybar rofi mako grim slurp
            wl-copy cliphist playerctl
            thunar ranger pavucontrol notify-send nmcli pactl firefox
            spotify slack steam
        )
        for command in "${desktop_commands[@]}"; do
            doctor_require_command "$command"
        done

        doctor_require_path "/usr/lib/xdg-desktop-portal" "desktop portal"
        doctor_require_path "/usr/lib/xdg-desktop-portal-gtk" "GTK portal backend"
        doctor_require_path "/usr/lib/xdg-desktop-portal-wlr" "wlroots portal backend"
        doctor_require_path "/usr/share/themes/Nordic-darker" "Nordic-darker GTK theme"

        if command -v fc-list >/dev/null 2>&1 && fc-list -q "FiraCode Nerd Font"; then
            log_success "FiraCode Nerd Font"
        else
            log_error "Missing FiraCode Nerd Font"
            DOCTOR_FAILURES=$((DOCTOR_FAILURES + 1))
        fi

        if command -v sway >/dev/null 2>&1 && sway --version 2>/dev/null | grep -qi swayfx; then
            log_success "SwayFX runtime"
        else
            log_error "SwayFX is required by the committed Sway effects"
            DOCTOR_FAILURES=$((DOCTOR_FAILURES + 1))
        fi

        doctor_require_command rex
        if rex_server_at_boot; then
            log_success "Rex server starts at boot (rex.socket, lingering)"
        else
            log_error "Rex server does not start at boot; run ./install.sh or rex server install"
            DOCTOR_FAILURES=$((DOCTOR_FAILURES + 1))
        fi

        doctor_optional_command docker
        doctor_optional_command kubectl
        if [[ ! -f "$HOME/.config/waybar/modules/mailsecrets.py" ]]; then
            log_warning "Waybar mail counter is disabled until mailsecrets.py exists"
        fi
    fi

    if [[ "$DOCTOR_FAILURES" -gt 0 ]]; then
        log_error "Doctor found $DOCTOR_FAILURES missing required component(s)"
        return 1
    fi

    log_success "Runtime dependencies are present"
}

# This mode never materializes legacy symlinks: following one could change an
# active config, another checkout, or a shared executable outside this HOME.
additive_target_available() {
    local target="$1" parent
    if [[ -e "$target" || -L "$target" ]]; then
        log_info "Keeping existing path: $target"
        return 1
    fi
    parent="$(dirname "$target")"
    while [[ "$parent" != "$HOME" && "$parent" != "/" ]]; do
        if [[ -L "$parent" || ( -e "$parent" && ! -d "$parent" ) ]]; then
            log_info "Keeping existing parent path: $parent"
            return 1
        fi
        parent="$(dirname "$parent")"
    done
    return 0
}

install_additive_file() {
    local source="$1" target="$2"
    additive_target_available "$target" || return 0
    if [[ ! -f "$source" || -L "$source" ]]; then
        log_error "Additive source is missing or not a regular file: $source"
        return 1
    fi
    install_file "$source" "$target"
}

kitty_theme_additions_safe() {
    local line
    [[ "$OS" == "macos" ]] || return 1
    [[ -f "$HOME/.config/kitty/kitty.conf" && -f "$HOME/.config/kitty/current-theme.conf" ]] || return 1
    cmp -s "$HOME/.config/kitty/kitty.conf" "$DOTFILES_DIR/darwin/kitty.conf" || return 1
    cmp -s "$HOME/.config/kitty/current-theme.conf" "$DOTFILES_DIR/common/themes/current-theme.conf" || return 1
    # An include glob (or a missing selected theme) could activate a new file.
    # Permit the known single-theme include graph only, even if repo defaults change.
    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" =~ ^[[:space:]]*(include|globinclude|envinclude|geninclude)[[:space:]] ]]; then
            [[ "$line" == "include current-theme.conf" ]] || return 1
        fi
    done < "$DOTFILES_DIR/darwin/kitty.conf"
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$line" =~ ^[[:space:]]*(include|globinclude|envinclude|geninclude)[[:space:]] ]] && return 1
    done < "$DOTFILES_DIR/common/themes/current-theme.conf"
    return 0
}

install_preserving_existing() {
    log_step "Keeping existing appearance, shortcuts, commands, and active configs"
    log_info "Skipping packages, shell/editor configs, plugins, Git/SSH policy, schedules, and AI context"

    install_private_skills "$HOME/.agents/skills" "$HOME/.claude/skills"

    if kitty_theme_additions_safe; then
        local theme
        for theme in "$DOTFILES_DIR/common/themes/"*.conf; do
            [[ "$(basename "$theme")" == "current-theme.conf" ]] && continue
            install_additive_file "$theme" "$HOME/.config/kitty/$(basename "$theme")"
        done
    else
        log_info "Keeping Kitty theme directory unchanged (custom, missing, or unverified active config)"
    fi

    local helper name
    for helper in sudo-askpass vim-plug-update; do
        name="$helper.sh"
        if command -v "$helper" >/dev/null 2>&1; then
            log_info "Keeping existing command: $helper"
            continue
        fi
        install_additive_file "$DOTFILES_DIR/scripts/$name" "$HOME/.local/bin/$helper"
    done

    if [[ "$DRY_RUN" == "true" ]]; then
        log_success "Preview complete; no files changed"
    else
        log_success "Preserving install complete; existing Mac configs and tools were retained"
        [[ -n "$AUDIT_LOG" ]] && log_info "Audit log: $AUDIT_LOG"
    fi
    log_info "No shell reload is needed; manual helpers run only when explicitly invoked"
}

antigravity_installed() {
    command -v agy >/dev/null 2>&1 || command -v antigravity >/dev/null 2>&1 ||
        [[ "$OS" == "macos" && ( -d /Applications/Antigravity.app || -d "$HOME/Applications/Antigravity.app" ) ]]
}

# Main installation function
main() {
    # Find user-installed CLIs (claude, codex, rtk) even from a non-interactive shell
    local dir
    for dir in "$HOME/.local/bin" "$HOME/.cargo/bin"; do
        if [[ -d "$dir" && ":$PATH:" != *":$dir:"* ]]; then PATH="$dir:$PATH"; fi
    done

    echo -e "${CYAN}"
    echo "╔══════════════════════════════════════════════════════════════╗"
    echo "║                    Dotfiles Installer                       ║"
    echo "║              Universal Unix/Linux/macOS                     ║"
    echo "╚══════════════════════════════════════════════════════════════╝"
    echo -e "${NC}"

    detect_os
    detect_environment

    if [[ "$DOCTOR_MODE" == "true" ]]; then
        run_doctor
        return
    fi

    if [[ "$DRY_RUN" == "true" ]]; then
        log_warning "DRY RUN MODE - No changes will be made"
    fi

    if [[ "$PRESERVE_EXISTING" == "true" ]]; then
        install_preserving_existing
        return
    fi

    # Install packages if requested
    if [[ "$INSTALL_PACKAGES" == "true" ]] && [[ "$MINIMAL_MODE" == "false" ]]; then
        case "$OS" in
            macos)
                install_packages_macos
                ;;
            linux)
                install_packages_linux
                ;;
            *)
                log_warning "Unknown OS: $OS. Skipping package installation."
                ;;
        esac
    else
        log_info "Skipping package installation"
    fi

    # Install configurations in dependency order
    install_shell_configs      # 1. Shell configs (.bashrc, .zshrc) - foundation
    install_git_config         # 2. Git configuration (.gitconfig)
    install_git_hooks           # 2b. Personal global Git hooks
    install_ssh_config          # 2c. Shared SSH defaults (via Include)
    install_sshd_pq_kex         # 2d. sshd post-quantum-only key exchange - arch only
    install_rex                 # 2e. Rex repo, package, and server at boot - arch only
    install_shell_functions     # 3. Shell functions (depends on shell configs)
    install_terminal_config     # 4. Terminal configs (kitty, htop)
    install_desktop_configs     # 5. Linux desktop configs (sway/waybar/gtk) - arch only
    install_sway_wrapper        # 5b. /usr/local/bin/sway adds --unsupported-gpu - arch only
    install_firefox_config      # 6. Firefox profile chrome/content theme - arch only
    install_vim_config          # 7. Vim setup (plugins, settings, CoC compilation)
    install_neovim_config       # 8. Neovim bridge to Vim config
    install_vim_update_schedule # 8b. Weekly plugin update timer (systemd/launchd)
    install_optional_tools      # 9. Optional tools (fzf, etc.) - last
    install_ai_context          # 10. Shared agent instructions for installed assistants
    # The registrar embeds the worker path in a command run from other projects.
    if [[ -n "${CLAUDE_CONFIG_DIR:-}" && "$CLAUDE_CONFIG_DIR" != /* ]]; then
        CLAUDE_CONFIG_DIR="$(python3 -c 'import os; print(os.path.abspath(os.environ["CLAUDE_CONFIG_DIR"]))')"
    fi
    install_private_skills      # 11. Active skills from the authenticated private submodule
    if [[ "$MINIMAL_MODE" == "false" ]] && antigravity_installed; then
        install_file "$DOTFILES_DIR/common/antigravity/skills.json" "$HOME/.gemini/config/skills.json"
    fi
    setup_rtk                   # 12. rtk hooks for installed assistants (after AI context)
    setup_agent_hooks
    backup_local_overrides

    if [[ "$CHECK_MODE" == "true" ]]; then
        if [[ "$CHECK_FAILURES" -gt 0 ]]; then
            log_error "$CHECK_FAILURES of $CHECKED_FILES managed files or requirements differ"
            return 1
        fi
        log_success "All $CHECKED_FILES managed files match the repo"
        return 0
    fi

    if [[ "$BACKUP_ONLY" == "true" ]]; then
        if [[ "$DRY_RUN" == "true" ]]; then
            log_info "Dry run: no files were backed up (see the 'Would backup' lines above)"
        else
            log_success "Backed up $BACKED_UP_FILES live files to $BACKUP_DIR"
            [[ -n "$AUDIT_LOG" ]] && log_info "Audit log: $AUDIT_LOG"
        fi
        return 0
    fi
    
    echo -e "${GREEN}"
    echo "╔══════════════════════════════════════════════════════════════╗"
    echo "║                   Installation Complete!                    ║"
    echo "╚══════════════════════════════════════════════════════════════╝"
    echo -e "${NC}"

    if [[ -d "$BACKUP_DIR" ]]; then
        log_info "Backups saved to: $BACKUP_DIR"
        if [[ -n "$AUDIT_LOG" ]]; then
            log_info "Audit log: $AUDIT_LOG"
        fi
    fi

    log_info "Please run: source ~/.bashrc  (or source ~/.zshrc)"

    if [[ "$MINIMAL_MODE" == "false" ]]; then
        echo
        log_info "Try these new commands:"
        echo "  git ch          # Fuzzy branch checkout"
        echo "  git fadd        # Interactive file staging"
        echo "  git flog        # Browse commits"
        echo "  kctx            # Switch kubectl context with fzf"
    fi
}

# Run main function
main "$@"
