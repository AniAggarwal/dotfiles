pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls.Basic as Basic
import QtQuick.Layouts
import Quickshell.Services.Pipewire
import "BarStyle.js" as BarStyle

Basic.ComboBox {
    id: picker

    required property BarPopup panel
    required property string label
    required property PwNode device
    required property list<PwNode> devices
    property var profiles: []
    property bool input: false
    property bool compact: false
    readonly property BarState theme: panel.theme
    readonly property bool popupHovered: popup.visible && listHover.hovered
    readonly property string deviceName: device ? device.description || device.name : ""
    readonly property var entries: devices.map(node => ({
        name: node.description || node.name,
        value: node,
        node: node,
        kind: "",
        card: "",
        profile: ""
    })).concat(profiles.map(entry => ({
        name: entry.name,
        value: entry.card + ":" + entry.profile,
        node: null,
        kind: entry.kind || "",
        card: entry.card,
        profile: entry.profile
    })))
    signal deviceSelected(PwNode device)
    signal profileSelected(string card, string profile)

    function iconFor(node, kind) {
        if (input)
            return BarStyle.icons.microphone;
        switch (kind || BarStyle.outputKind(node)) {
        case "bluetooth": return BarStyle.icons.bluetoothAudio;
        case "headphones": return BarStyle.icons.headphones;
        case "hdmi": return BarStyle.glyph(0xF0379);
        default: return BarStyle.icons.volumeHigh;
        }
    }

    Layout.fillWidth: !compact
    implicitWidth: compact ? 52 : 180
    implicitHeight: compact ? 30 : 48
    enabled: count > 0
    hoverEnabled: true
    leftPadding: compact ? 8 : 0
    rightPadding: 25

    model: entries
    textRole: "name"
    valueRole: "value"
    currentValue: device
    Accessible.name: label + (deviceName ? ", " + deviceName : "")
    // Pin the panel when the ComboBox consumes the press.
    onPressedChanged: if (pressed && panel.active) panel.host.pinned = true
    onActivated: index => {
        const entry = picker.entries[index];
        if (!entry)
            return;
        if (entry.node)
            deviceSelected(entry.node);
        else if (entry.card && entry.profile)
            profileSelected(entry.card, entry.profile);
    }

    background: Rectangle {
        radius: BarStyle.radius.control
        color: Qt.alpha(picker.down ? picker.theme.accent : picker.theme.foreground,
            picker.down ? 0.15 : picker.hovered ? 0.10 : picker.compact ? 0.06 : 0)
        border.color: picker.visualFocus || picker.down ? Qt.alpha(picker.theme.accent, 0.45) : "transparent"
    }

    indicator: Icon {
        x: picker.width - width - (picker.compact ? 7 : 5)
        y: (picker.height - height) / 2
        size: 15
        text: BarStyle.glyph(0xF0140)
        color: picker.down ? picker.theme.accent : picker.theme.secondary
        rotation: picker.down ? 180 : 0
        opacity: picker.enabled ? 1 : 0.45
        Behavior on rotation { NumberAnimation { duration: BarStyle.motion.fast } }
    }

    contentItem: RowLayout {
        spacing: 9

        Rectangle {
            visible: !picker.compact
            Layout.preferredWidth: 35
            Layout.preferredHeight: 35
            radius: 10
            color: Qt.alpha(picker.theme.accent, picker.input ? 0.10 : 0.18)

            Icon {
                anchors.centerIn: parent
                text: picker.iconFor(picker.device)
                color: picker.theme.accent
            }
        }

        Icon {
            visible: picker.compact
            Layout.fillWidth: true
            text: picker.iconFor(picker.device)
            size: 15
            color: picker.theme.accent
        }

        ColumnLayout {
            visible: !picker.compact
            Layout.fillWidth: true
            spacing: 0

            PanelText {
                text: picker.label
                color: picker.theme.secondary
                font.pixelSize: BarStyle.popupFontSize - 2
            }

            PanelText {
                Layout.fillWidth: true
                text: picker.deviceName || (picker.count ? "Select a device" : "No device available")
                color: picker.theme.foreground
                font.weight: Font.DemiBold
                elide: Text.ElideRight
            }
        }
    }

    delegate: Basic.ItemDelegate {
        id: option
        required property int index
        required property var model
        readonly property bool selected: !!model.node && model.node === picker.device

        width: ListView.view.width
        implicitHeight: 36
        text: model.name
        highlighted: picker.highlightedIndex === index
        hoverEnabled: true
        padding: 8

        background: Rectangle {
            anchors.fill: parent
            anchors.margins: 2
            radius: BarStyle.radius.control - 2
            color: option.highlighted || option.hovered ? Qt.alpha(picker.theme.accent, 0.16) : "transparent"
        }

        contentItem: RowLayout {
            spacing: 8

            Icon {
                text: picker.iconFor(option.model.node, option.model.kind)
                size: 15
                color: option.selected ? picker.theme.accent : picker.theme.secondary
            }
            PanelText {
                Layout.fillWidth: true
                text: option.text
                color: picker.theme.foreground
                font.weight: option.selected ? Font.DemiBold : Font.Normal
                elide: Text.ElideRight
            }
            Icon {
                opacity: option.selected ? 1 : 0
                text: BarStyle.icons.check
                size: 15
                color: picker.theme.accent
            }
        }
    }

    // Keep the list within the mixer's Wayland input region, including for the small app button.
    popup.popupType: Basic.Popup.Item
    popup.padding: 5
    popup.width: compact ? Math.min(310, panel.width - 2 * panel.padding) : width
    popup.x: width - popup.width
    popup.y: height + 3
    popup.topMargin: panel.y + panel.padding
    popup.bottomMargin: panel.Window.height - panel.y - panel.height + panel.padding
    popup.height: Math.min(popup.contentItem.implicitHeight + popup.verticalPadding,
        220, Math.max(0, panel.height - 2 * panel.padding))
    popup.background: Rectangle {
        radius: BarStyle.radius.card
        color: picker.theme.background
        border.color: Qt.alpha(picker.theme.foreground, 0.19)
    }
    popup.contentItem: ListView {
        clip: true
        implicitHeight: contentHeight
        model: picker.delegateModel
        currentIndex: picker.highlightedIndex
        highlightMoveDuration: 0
        Basic.ScrollIndicator.vertical: Basic.ScrollIndicator { palette.mid: picker.theme.secondary }

        HoverHandler { id: listHover; cursorShape: Qt.PointingHandCursor }
    }
    onVisibleChanged: if (!visible) popup.close()

    HoverHandler { cursorShape: picker.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor }

    onPopupHoveredChanged: {
        if (popupHovered)
            panel.hoveredChildMenu = picker;
        else if (panel?.hoveredChildMenu === picker)
            panel.hoveredChildMenu = null;
    }
}
