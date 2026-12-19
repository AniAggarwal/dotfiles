#!/bin/sh
# Install iwd's config (6 GHz first, then 5 GHz, 2.4 GHz last). Run as yourself; asks for sudo once.
# Restarting iwd drops Wi-Fi for a few seconds; NetworkManager reconnects on its own.
set -eu
cd "$(dirname "$0")"

sudo rm -f /etc/iwd/main.conf.pre-dotfiles
sudo install -Dm644 -o root -g root main.conf /etc/iwd/main.conf
sudo systemctl restart iwd
echo "Installed /etc/iwd/main.conf and restarted iwd."
