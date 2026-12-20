import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Services.UPower
import "BarStyle.js" as BarStyle

BarPopup {
    id: card

    required property UPowerDevice battery
    property UPowerDevice healthBattery
    readonly property bool charging: battery?.state === UPowerDeviceState.Charging
    readonly property bool discharging: battery?.state === UPowerDeviceState.Discharging
    readonly property real remaining: charging ? battery.timeToFull : discharging ? battery.timeToEmpty : 0

    // Charge limit through UPower (it stops charging at the end threshold and resumes below the
    // start one). Read when the panel opens.
    readonly property string devicePath: "/org/freedesktop/UPower/devices/battery_" + (battery?.nativePath || "BAT0")
    property bool limitSupported: false
    property bool limitEnabled: false
    property int limitStart: 0
    property int limitEnd: 0
    property int cycles: -1

    property bool editable: false
    property bool editing: false
    readonly property bool busy: limitReader.running || limitWriter.running

    onVisibleChanged: {
        editing = false;
        if (visible && !busy)
            limitReader.running = true;
    }

    Process {
        id: limitReader
        command: ["sh", "-c", "busctl get-property org.freedesktop.UPower \"$1\" org.freedesktop.UPower.Device "
            + "ChargeThresholdSupported ChargeThresholdEnabled ChargeStartThreshold ChargeEndThreshold; "
            + "cat /sys/class/power_supply/*/cycle_count 2>/dev/null | head -n1; "
            + "test -f /sys/class/power_supply/BAT0/charge_control_start_threshold && "
            + "test -f /sys/class/power_supply/BAT0/charge_control_end_threshold && cat /sys/class/dmi/id/sys_vendor", "sh", card.devicePath]
        stdout: StdioCollector {
            onStreamFinished: {
                const lines = text.trim().split("\n").map(line => line.trim().split(/\s+/).pop());
                card.limitSupported = lines[0] === "true";
                card.limitEnabled = lines[1] === "true";
                card.limitStart = Number(lines[2]) || 0;
                card.limitEnd = Number(lines[3]) || 0;
                card.editable = card.devicePath.endsWith("/battery_BAT0")
                    && text.trim().endsWith("Dell Inc.") && card.limitStart >= 50
                    && card.limitEnd <= 100 && card.limitStart + 5 <= card.limitEnd;
                card.cycles = lines.length > 4 && Number.isFinite(Number(lines[4])) ? Number(lines[4]) : -1;
            }
        }
    }

    Process {
        id: limitWriter
        onExited: code => {
            if (code !== 0 && code !== 126)
                Quickshell.execDetached(["notify-send", "Charge limit", "Could not apply the charge limit. Check authorization and battery settings."]);
            else if (code === 0 && command[0] === "pkexec")
                Quickshell.execDetached(["notify-send", "Charge limit saved", command[3] + "–" + command[4] + "%"]);
            limitReader.running = true;
        }
    }

    function setLimit(enabled) {
        if (busy)
            return;
        limitWriter.command = ["busctl", "call", "org.freedesktop.UPower", devicePath, "org.freedesktop.UPower.Device",
            "EnableChargeThreshold", "b", enabled ? "true" : "false"];
        limitWriter.running = true;
    }

    panelWidth: 268
    panelHeight: batteryContent.implicitHeight + 28

    function duration(seconds) {
        const minutes = Math.round(seconds / 60);
        return minutes >= 60 ? Math.floor(minutes / 60) + " h " + (minutes % 60) + " min" : minutes + " min";
    }

    component Detail: RowLayout {
        property string name
        property string value
        Layout.fillWidth: true
        visible: !!value

        PanelText { text: parent.name; color: card.theme.secondary }
        Item { Layout.fillWidth: true }
        PanelText { text: parent.value; color: card.theme.foreground }
    }

    ColumnLayout {
        id: batteryContent
        width: parent.width
        spacing: 8

        Detail {
            name: "Battery"
            value: Math.round((card.battery?.percentage || 0) * 100) + "%"
        }
        UsageBar {
            Layout.fillWidth: true
            theme: card.theme
            fraction: card.battery?.percentage || 0
        }
        Detail {
            name: "Status"
            value: card.charging ? "Charging" : card.discharging ? "On battery"
                : card.battery?.state === UPowerDeviceState.FullyCharged ? "Full" : "Plugged in"
        }
        Detail {
            name: card.charging ? "Until full" : "Time remaining"
            value: card.remaining > 0 ? card.duration(card.remaining) : ""
        }
        Detail {
            name: card.charging ? "Charge rate" : "Power draw"
            value: Math.abs(card.battery?.changeRate || 0) >= 0.1
                ? Math.abs(card.battery.changeRate).toFixed(1) + " W" : ""
        }
        Detail {
            name: "Battery health"
            value: card.healthBattery?.healthSupported
                ? Math.round(card.healthBattery.healthPercentage) + "%" : ""
        }
        Detail {
            name: "Cycles"
            // Some firmware reports 0 instead of leaving the counter out.
            value: card.cycles > 0 ? String(card.cycles) : ""
        }

        Divider { theme: card.theme; visible: card.limitSupported }

        RowLayout {
            Layout.fillWidth: true
            visible: card.limitSupported

            Icon {
                text: BarStyle.icons.batteryLimit
                color: card.limitEnabled ? card.theme.accent : card.theme.secondary
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 0
                PanelText { text: "Charge limit"; color: card.theme.foreground }
                PanelText {
                    text: limitWriter.running ? "Applying…" : card.editing ? "At least 5 points apart"
                        : card.limitStart + "–" + card.limitEnd + "%"
                    color: card.theme.secondary
                    font.pixelSize: BarStyle.popupFontSize - 2
                }
            }
            Item { Layout.fillWidth: true }
            PanelButton {
                theme: card.theme
                visible: card.editable && !card.editing
                label: "Edit"
                hint: "Edit charge limits"
                enabled: !card.busy
                onActivated: {
                    range.start = card.limitStart;
                    range.end = card.limitEnd;
                    card.editing = true;
                }
            }
            PanelButton {
                theme: card.theme
                label: card.limitEnabled ? "On" : "Off"
                hint: "Charge limit"
                selected: card.limitEnabled
                enabled: !card.busy && !card.editing
                opacity: card.editing ? 0.5 : 1
                onActivated: card.setLimit(!card.limitEnabled)
            }
        }

        ChargeRange {
            id: range
            Layout.fillWidth: true
            visible: card.editing
            theme: card.theme
        }
        RowLayout {
            visible: card.editing
            Layout.fillWidth: true
            Item { Layout.fillWidth: true }
            PanelButton {
                theme: card.theme
                label: "Cancel"
                onActivated: card.editing = false
            }
            PanelButton {
                theme: card.theme
                label: "Apply"
                enabled: !card.busy && (range.start !== card.limitStart || range.end !== card.limitEnd)
                selected: enabled
                opacity: enabled ? 1 : 0.45
                onActivated: {
                    limitWriter.command = ["pkexec", "/usr/bin/bash", Quickshell.shellPath("charge-limit.sh"),
                        String(range.start), String(range.end)];
                    limitWriter.running = true;
                    card.close();
                }
            }
        }
    }
}
