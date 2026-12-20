#!/usr/bin/bash
# UPower reads CHARGE_LIMIT when it enumerates the battery. Keep its toggle
# and the firmware in sync across restarts, including when limits are off.
set -eu
[[ $# == 2 && $1 =~ ^[5-9][0-9]$ && $2 =~ ^([5-9][0-9]|100)$ ]] || exit 2
(( $2 - $1 >= 5 )) || exit 2
battery=/sys/class/power_supply/BAT0
[[ $(< /sys/class/dmi/id/sys_vendor) == 'Dell Inc.' && -e $battery/charge_control_start_threshold &&
   -e $battery/charge_control_end_threshold ]] || exit 3

rule=/etc/udev/rules.d/80-ani-charge-limit.rules
marker='# Managed by ani-bar'
previous=''
if [[ -e $rule ]]; then
    previous=$(< "$rule")
    [[ $previous == "$marker"$'\n'* ]] || exit 4
fi

refresh() {
    udevadm control --reload && udevadm trigger --action=change --settle --subsystem-match=power_supply --sysname-match=BAT0 &&
        systemctl restart upower.service
}

device=/org/freedesktop/UPower/devices/battery_BAT0
read_limits() {
    busctl get-property org.freedesktop.UPower "$device" org.freedesktop.UPower.Device \
        ChargeThresholdEnabled ChargeStartThreshold ChargeEndThreshold
}
before=$(read_limits)
enabled=${before%%$'\n'*}
matches() {
    [[ $(read_limits) == "$enabled"$'\n'"u $1"$'\n'"u $2" ]] || return 1
    [[ $enabled == 'b false' || ( $(< "$battery/charge_control_start_threshold") == "$1" &&
        $(< "$battery/charge_control_end_threshold") == "$2" ) ]]
}

tmp=$(mktemp "$rule.XXXXXX")
trap 'rm -f "$tmp"' EXIT
printf '%s\nSUBSYSTEM=="power_supply", KERNEL=="BAT0", ENV{CHARGE_LIMIT}="%s,%s"\n' "$marker" "$1" "$2" > "$tmp"
chmod 644 "$tmp"
mv "$tmp" "$rule"
if refresh; then
    # The bus name can be ready before the battery has been enumerated.
    for attempt in {1..15}; do
        if matches "$1" "$2"; then
            exit 0
        fi
        sleep 0.2
    done
fi

if [[ -n $previous ]]; then
    printf '%s\n' "$previous" > "$rule"
else
    rm "$rule"
fi
refresh
exit 5
