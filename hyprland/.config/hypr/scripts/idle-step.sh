#!/bin/sh
# idle-step.sh dim|undim|lock|screen-off|suspend
#
# The bar's Keep Awake flag skips timeout actions. Undim still restores brightness after dimming.
state="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/ani-bar"
awake="$state/keep-awake"
# Set only when this script dimmed, so undim never restores a stale saved brightness.
dimmed="$state/dimmed"

case "$1" in
dim)
    [ -e "$awake" ] && exit 0
    mkdir -p "$state"
    brightnessctl -s set 10                 # backlight to minimum; 0 is black on the OLED panel
    brightnessctl -sd dell::kbd_backlight set 0
    touch "$dimmed"
    ;;
undim)
    [ -e "$dimmed" ] || exit 0
    rm -f "$dimmed"
    brightnessctl -r
    brightnessctl -rd dell::kbd_backlight
    ;;
lock)
    [ -e "$awake" ] || loginctl lock-session
    ;;
screen-off)
    [ -e "$awake" ] || hyprctl dispatch 'hl.dsp.dpms({ action = "off" })'
    ;;
suspend)
    [ -e "$awake" ] || systemctl suspend
    ;;
*)
    echo "usage: idle-step.sh dim|undim|lock|screen-off|suspend" >&2
    exit 2
    ;;
esac
