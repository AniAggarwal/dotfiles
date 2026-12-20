#!/usr/bin/env bash

supply=/sys/class/power_supply
previous_ac=""
alert_level=0

notify() {
    dunstify -u "$1" -a "Battery Notifications" -c "$2" "$3" "$4"
}

check_battery() {
    local ac status percent level title urgency
    local battery=$supply/BAT0
    read -r ac < "$supply/AC/online" || return
    [[ $ac == 0 || $ac == 1 ]] || return
    read -r status < "$battery/status" || return

    # A charge cap can leave the laptop plugged in without charging.
    # Only announce cable changes, never the initial state or a mode change.
    if [[ -n $previous_ac && $ac != "$previous_ac" ]]; then
        if [[ $ac == 0 ]]; then
            notify low battery "Battery Unplugged" "Running on battery."
        elif [[ $status == Charging ]]; then
            notify low battery "Battery Charging" "Battery is now charging."
        else
            notify low battery "Power Connected" "Running on external power."
        fi
    fi
    previous_ac=$ac

    # A weak adapter can be online while the battery still drains.
    if [[ $ac == 1 && $status != Discharging ]]; then
        alert_level=0
        return
    fi
    [[ $status == Discharging && $(< "$battery/present") == 1 ]] || return
    read -r percent < "$battery/capacity" || return
    [[ $percent =~ ^([0-9]|[1-9][0-9]|100)$ ]] || return

    # Confirm a zero after the hardware has had a chance to settle.
    if [[ $percent == 0 ]]; then
        sleep 1
        [[ $(< "$battery/capacity") == 0 && $(< "$battery/present") == 1 &&
           $(< "$battery/status") == Discharging && $(< "$supply/AC/online") == "$ac" ]] || return
    fi

    if (( percent <= 5 )); then
        level=3 title="Critical Battery" urgency=critical
    elif (( percent <= 10 )); then
        level=2 title="Very Low Battery" urgency=critical
    elif (( percent <= 25 )); then
        level=1 title="Low Battery" urgency=normal
    else
        return
    fi

    # A fluctuating percentage must not repeat or downgrade a warning.
    if (( level > alert_level )); then
        notify "$urgency" system "$title" "Battery level is $percent%" && alert_level=$level
    fi
}

# Use kernel events only as wakeups. Read a fresh snapshot on startup and
# once per minute in case the firmware omits a capacity change event.
watch_battery() {
    local event
    check_battery
    while true; do
        if read -r -t 60 event; then
            [[ $event == *"/power_supply/BAT0 "* ||
               $event == *"/power_supply/AC "* ]] || continue
        elif (( $? <= 128 )); then
            return
        fi
        check_battery
    done
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    while true; do
        watch_battery < <(udevadm monitor --kernel --subsystem-match=power_supply)
        sleep 5
    done
fi
