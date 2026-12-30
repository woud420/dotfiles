.PHONY: all help install install-minimal install-no-packages install-preserve-existing install-dry-run install-copy install-git-hooks check shellcheck check-live test-install check-editor doctor backup brew-sync clean-backup
.ONESHELL:

SHELL		= /bin/bash
DOTFILE_DIR	:= $(shell dirname $(realpath $(lastword $(MAKEFILE_LIST))))
OS			:= $(shell uname -s | tr '[:upper:]' '[:lower:]')

# Main install targets using the universal installer
all: install
install:
	$(DOTFILE_DIR)/install.sh

install-minimal:
	$(DOTFILE_DIR)/install.sh --minimal

install-no-packages:
	$(DOTFILE_DIR)/install.sh --no-packages

install-preserve-existing:
	$(DOTFILE_DIR)/install.sh --preserve-existing

install-dry-run:
	$(DOTFILE_DIR)/install.sh --dry-run

install-copy:
	$(DOTFILE_DIR)/install.sh --copy

# Only the three legacy Waybar modules still rely on unquoted expansions.
WAYBAR_MODULES := $(wildcard linux/arch/.config/waybar/modules/*.sh)
WAYBAR_LEGACY := $(filter %/spotify.sh %/system-graph.sh %/weather.sh,$(WAYBAR_MODULES))
SHELLCHECK_RULES := SC2148,SC2164,SC3010,SC3040

shellcheck:
	set -e
	shellcheck --severity=error common/shell-functions/*.sh
	shellcheck -i $(SHELLCHECK_RULES),SC2086 install.sh scripts/*.sh common/shell-functions/*.sh \
		common/git/hooks/pre-commit common/git/hooks/pre-push linux/arch/bin/sway \
		linux/arch/.config/sway/scripts/* linux/arch/.config/waybar/waybar.sh \
		$(filter-out $(WAYBAR_LEGACY),$(WAYBAR_MODULES))
	shellcheck -s bash -i SC2086,SC2164 common/shell/.bash_profile common/shell/.bashrc \
		common/shell/.bashrc.server common/shell/.gnu_aliases
	$(if $(WAYBAR_LEGACY),shellcheck -i $(SHELLCHECK_RULES) $(WAYBAR_LEGACY))

check: test-install
	bash -n $(DOTFILE_DIR)/install.sh
	bash -n $(DOTFILE_DIR)/scripts/check-editor-parity.sh
	bash -n $(DOTFILE_DIR)/scripts/test-install.sh
	bash -n $(DOTFILE_DIR)/scripts/vim-plug-update.sh

check-live:
	$(DOTFILE_DIR)/install.sh --check

doctor:
	$(DOTFILE_DIR)/install.sh --doctor

backup:
	$(DOTFILE_DIR)/install.sh --backup-only

test-install:
	$(DOTFILE_DIR)/scripts/test-install.sh
	python3 $(DOTFILE_DIR)/scripts/test-preserve-existing.py

check-editor:
	$(DOTFILE_DIR)/scripts/check-editor-parity.sh

install-git-hooks:
	mkdir -p $(HOME)/.config/git/hooks
	for hook in $(DOTFILE_DIR)/common/git/hooks/*; do \
		if [[ -f "$$hook" && "$$(basename "$$hook")" != "README.md" ]]; then \
			cp -f "$$hook" "$(HOME)/.config/git/hooks/$$(basename "$$hook")"; \
			chmod +x "$(HOME)/.config/git/hooks/$$(basename "$$hook")"; \
		fi; \
	done
	git config --global core.hooksPath "~/.config/git/hooks"

brew-sync:
	brew bundle dump --force --file=$(DOTFILE_DIR)/darwin/Brewfile

# Cleanup
clean-backup:
	@echo "Removing old backup directories..."
	find $(HOME) -maxdepth 1 -name ".dotfiles-backup-*" -type d -mtime +30 -exec rm -rf {} \;

# Help
help:
	@echo "Dotfiles Installation Options:"
	@echo ""
	@echo "  make install            # Full installation with regular file copies"
	@echo "  make install-minimal    # Minimal config for servers/containers"
	@echo "  make install-no-packages # Install configs only, skip packages"
	@echo "  make install-preserve-existing # Keep Mac configs; sync skills and add safe helpers/themes"
	@echo "  make install-dry-run    # Show what would be installed"
	@echo "  make install-git-hooks  # Install personal global Git hooks only"
	@echo ""
	@echo "Checks:"
	@echo "  make check              # Lint installer scripts + run smoke test"
	@echo "  make shellcheck         # Check shell scripts, hooks and Bash startup files"
	@echo "  make check-live         # Compare managed live files with the repo"
	@echo "  make test-install       # Run the installer against a temp HOME"
	@echo "  make check-editor       # Verify vim/nvim behavior parity"
	@echo "  make doctor             # Check runtime dependencies"
	@echo ""
	@echo "Maintenance:"
	@echo "  make brew-sync          # Update Brewfile with current packages"
	@echo "  make backup             # Back up managed live files without installing"
	@echo "  make clean-backup       # Remove old backup directories (30+ days)"
	@echo ""
	@echo "Direct script usage:"
	@echo "  ./install.sh --help  # Show all script options"

.PHONY: lint-tools static-checks lint-all
lint-all static-checks: export PATH := $(CURDIR)/ci/lint/.tools/bin:$(PATH)

lint-tools:
	bash ci/lint/setup.sh

static-checks:
	bash ci/lint/checks.sh

lint-all: static-checks shellcheck
	python3 ci/lint/new_code.py
