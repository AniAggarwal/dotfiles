#!/bin/sh
# Build and install the camera and mic kill switches. Run as yourself; asks for sudo once.
#   ./install.sh              build, install (again after a git pull is fine)
#   ./install.sh --uninstall  turn the mic and camera back on, then remove everything
set -eu
cd "$(dirname "$0")"

lib=/usr/local/lib/privacy-switch
policy=/usr/share/polkit-1/actions/org.ani.privacy-switch.policy
unit=/etc/systemd/system/privacy-mic.service
cleanup_rule=/etc/udev/rules.d/70-privacy-mic-cleanup.rules
coredump_conf=/etc/systemd/coredump.conf.d/disable.conf

if [ "${1:-}" = --uninstall ]; then
    if [ -x /usr/local/bin/privacy-switch ]; then
        sudo /usr/local/bin/privacy-switch mic-on
        sudo /usr/local/bin/privacy-switch camera-on || true
    fi
    sudo systemctl disable --now privacy-mic.service 2>/dev/null || true
    sudo rm -f "$unit" "$policy" "$cleanup_rule" "$coredump_conf" /etc/udev/rules.d/71-privacy-camera-uaccess.rules /usr/local/bin/privacy-switch
    sudo rm -rf "$lib"
    sudo udevadm control --reload
    sudo systemctl daemon-reload
    echo "Uninstalled."
    exit 0
fi
[ "$#" -eq 0 ] || { echo "usage: $0 [--uninstall]" >&2; exit 64; }

need() { command -v "$1" >/dev/null || { echo "missing $1: sudo pacman -S $2" >&2; exit 1; }; }
need clang clang
need cc gcc
need bpftool bpf
[ -f /usr/include/bpf/bpf_helpers.h ] || { echo "missing libbpf headers: sudo pacman -S libbpf" >&2; exit 1; }

b=$(mktemp -d)
trap 'rm -rf "$b"' EXIT
clang -O2 -g -Wall -target bpf -D__TARGET_ARCH_x86 -c mic-guard.bpf.c -o "$b/mic-guard.bpf.o"
cc -O2 -Wall -Wextra -o "$b/mic-lock" mic-lock.c -lsystemd

printf '%s\n%s\n' \
    '# Remove userspace-mknod capture nodes when a sound card is unplugged.' \
    'ACTION=="remove", SUBSYSTEM=="sound", KERNEL=="pcmC[0-9]*D[0-9]*c", RUN+="/usr/bin/rm -f /dev/snd/%k"' \
    > "$b/70-privacy-mic-cleanup.rules"

sudo install -d -o root -g root -m755 /etc/udev/rules.d
sudo install -o root -g root -m644 "$b/70-privacy-mic-cleanup.rules" "$cleanup_rule"
sudo sh -c 'for n in /dev/snd/pcmC*D*c; do if [ -c "$n" ] && [ ! -e "/sys/class/sound/${n##*/}" ]; then rm -f "$n"; fi; done'
sudo udevadm control --reload
sudo install -o root -g root -m755 privacy-switch /usr/local/bin/
sudo install -o root -g root -m644 org.ani.privacy-switch.policy "$policy"
sudo install -d -o root -g root -m755 "$lib"
sudo install -o root -g root -m755 "$b/mic-lock" "$lib/"
sudo install -o root -g root -m644 "$b/mic-guard.bpf.o" "$lib/"
sudo install -o root -g root -m644 privacy-mic.service "$unit"
sudo install -d -o root -g root -m755 /etc/systemd/coredump.conf.d
sudo install -o root -g root -m644 no-coredump.conf "$coredump_conf"
sudo systemctl daemon-reload
sudo systemctl enable privacy-mic.service
# Picks up a new build while the mic is off; does nothing while it is on (the unit's condition).
sudo systemctl restart privacy-mic.service
systemctl --no-pager --lines=3 status privacy-mic.service || true
