#!/bin/sh
# Install the Proton VPN namespace launcher for Brave Origin. Run as yourself; asks for sudo once.
#   ./install.sh              build wayland-guard, create _pvpn user, install helper and Polkit policy
#   ./install.sh --uninstall  tear down pvpn namespace (if idle) and remove installed files
set -eu
cd "$(dirname "$0")"

bin=/usr/local/bin/pvpn-browser
lib=/usr/local/lib/pvpn-browser
policy=/usr/share/polkit-1/actions/org.ani.pvpn.policy
netns_etc=/etc/netns/pvpn
jail_user=_pvpn
jail_home=/var/lib/pvpn-browser
tpl_dir=/etc/pvpn-browser
wg_conf=/etc/wireguard/pvpn.conf

if [ "${1:-}" = --uninstall ]; then
    if [ -x "$bin" ]; then
        sudo "$bin" --teardown || true
    fi
    sudo rm -f "$bin" "$policy"
    sudo rm -rf "$lib" "$netns_etc" "$jail_home"
    if getent passwd "$jail_user" >/dev/null 2>&1; then
        sudo userdel "$jail_user" 2>/dev/null || true
    fi
    echo "Uninstalled. Note: $wg_conf and $tpl_dir were left untouched."
    exit 0
fi
[ "$#" -eq 0 ] || { echo "usage: $0 [--uninstall]" >&2; exit 64; }

need() { command -v "$1" >/dev/null || { echo "missing $1: install $2" >&2; exit 1; }; }
need cc gcc
need ip iproute2
need wg wireguard-tools
need wg-quick wireguard-tools
need pkexec polkit
need setpriv util-linux
need flock util-linux
need python3 python
need useradd shadow
need brave-origin "brave-origin-bin (AUR)"

b=$(mktemp -d)
trap 'rm -rf "$b"' EXIT
cc -O2 -Wall -Wextra -o "$b/wayland-guard" wayland-guard.c

if ! getent passwd "$jail_user" >/dev/null 2>&1; then
    sudo useradd --system --home-dir "$jail_home" --no-create-home --shell /usr/bin/nologin "$jail_user"
fi
sudo usermod -aG video,render "$jail_user"
sudo install -d -o root -g root -m700 "$jail_home" "$tpl_dir"

sudo install -o root -g root -m755 pvpn-browser "$bin"
sudo install -d -o root -g root -m755 "$lib"
sudo install -o root -g root -m755 "$b/wayland-guard" "$lib/wayland-guard"
sudo install -o root -g root -m644 org.ani.pvpn.policy "$policy"

if ! sudo test -r "$wg_conf"; then
    echo "Warning: $wg_conf does not exist yet. Place your Proton Secure Core WireGuard config there (chmod 600; DNS defaults to Cloudflare Family 1.1.1.3/1.0.0.3) before launching." >&2
fi

echo "Installed $bin, $lib/wayland-guard, user $jail_user, and $policy."
