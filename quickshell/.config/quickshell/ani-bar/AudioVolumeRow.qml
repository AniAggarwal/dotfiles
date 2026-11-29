import QtQuick
import QtQuick.Layouts
import Quickshell.Services.Pipewire
import "BarStyle.js" as BarStyle

RowLayout {
    id: level
    required property BarState theme
    required property PwNode node
    required property string title
    required property string icon
    property string muteIcon: BarStyle.icons.volumeMute
    readonly property bool muted: node?.audio?.muted ?? false

    Layout.fillWidth: true
    spacing: 7
    visible: !!node?.audio

    PanelButton {
        theme: level.theme
        icon: level.muted ? level.muteIcon : level.icon
        selected: level.muted
        iconColor: level.muted ? level.theme.accent : level.theme.secondary
        hint: (level.muted ? "Unmute " : "Mute ") + level.title
        onActivated: if (level.node?.audio) level.node.audio.muted = !level.node.audio.muted
    }
    ControlSlider {
        Layout.fillWidth: true
        theme: level.theme
        to: 1.5
        stepSize: 0.05
        value: level.node?.audio?.volume || 0
        onMoved: if (level.node?.audio) level.node.audio.volume = value
        Accessible.name: level.title + " volume"
    }
    PanelText {
        Layout.preferredWidth: 38
        horizontalAlignment: Text.AlignRight
        text: Math.round((level.node?.audio?.volume || 0) * 100) + "%"
        color: level.muted ? level.theme.muted : level.theme.secondary
        font.pixelSize: BarStyle.popupFontSize - 1
        font.features: { "tnum": 1 }
    }
}
