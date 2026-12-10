# Machine: jm-home-box (Arch Linux)

- **OS:** Arch Linux
- **Packages:** pacman (`sudo pacman -S <package>`) and the AUR through yay
  (`yay -S <package>`)
- **Shell:** bash is the login shell; zsh is set up the same way
- **Desktop:** SwayFX (Wayland) with Waybar
- **Terminal:** Kitty
- **Dotfiles:** `~/workspace/dotfiles`
- **Projects:** `~/workspace/`

## Notes

- NVIDIA GPU with the `nvidia-open` driver
- Rex (Superlogical) from its own pacman repo; a personal Rex server starts at
  boot (`rex.socket` with lingering), and clients connect over SSH
- Catppuccin colours with the personal-pink Kitty background
- Modern CLI tools: ripgrep, fd, bat, eza
