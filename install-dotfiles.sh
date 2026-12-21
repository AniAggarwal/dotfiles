#!/usr/bin/bash

dir=~/dotfiles

usage() {
    echo "Usage: $0 [OPTIONS]"
    echo "Options:"
    echo "  -a, --all           Install all dotfiles, excluding those that require sudo"
    echo "  -s, --sudo          Install only dotfiles that require sudo"
    echo "  -d, --dir DIR       Directory where the dotfiles are installed (default: ~/dotfiles)"
    echo "  -h, --help          Display this help message"
}

install_all_no_sudo() {
    stow -d "$dir" -t ~/ zsh kitty herdr nvim bat conky easyeffects ignores bin hyprland quickshell swaylock-effects spotify-launcher rofi brave wireplumber pypr clamav journal-notify tmpfiles applications ssh-askpass ssh-agent deja-dup arch-audit makepkg cache-prune xdg netwatch aconfmgr-check themes
    stow -d "$dir" -t ~/ agents
    # Wallpaper palette for GTK and KDE apps. Needs: Graphite-Dark in ~/.local/share/themes, sudo pacman -S qt6ct
    "$dir/themes/.config/themes/dune/build-gtk-theme.sh"
    mkdir -p ~/.local/share/color-schemes
    ln -sfn ~/.config/themes/current/colors-kde.colors ~/.local/share/color-schemes/Dune.colors
    # Stow only links the unit files; enable them so they also run on a fresh install.
    systemctl --user daemon-reload
    systemctl --user enable --now netwatch.service journal-notify.service \
        aconfmgr-drift-check.timer arch-update-check.timer dev-cache-prune.timer deja-dup-prune.timer \
        arch-clamav-scan-daily.timer arch-clamav-scan-weekly.timer
    # Scan every commit for secrets (the repo is public). Needs: sudo pacman -S gitleaks
    git -C "$dir" config core.hooksPath .githooks
    # Neovim's Python venv (pynvim + debugpy). Needs: uv
    "$dir/bin/bin/nvim-python-setup"
}

install_all_sudo() {
    # Root-owned copies, not stow symlinks: see battery-optimizations/install.sh.
    sudo sh "$dir/battery-optimizations/install.sh"
    "$dir/privacy/install.sh"
    "$dir/pvpn/install.sh"
    "$dir/iwd/install.sh"
    sudo stow -d "$dir" -t /usr/share/grub/themes/ grub-theme
}

while [[ $# -gt 0 ]]
do
    key="$1"

    case $key in
        -a|--all)
            install_all_no_sudo
            echo "Note: battery-optimizations, privacy, pvpn, iwd, and grub-theme require sudo, skipping installation."
            ;;

        -s|--sudo)
            install_all_sudo
            ;;

        -d|--dir)
            dir="$2"
            shift
            ;;

        -h|--help)
            usage
            exit 0
            ;;

        *)
            echo "Invalid option: $1"
            exit 1
            ;;
    esac
    shift
done
