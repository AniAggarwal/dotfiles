import QtQuick
import QtQuick.Layouts
import Quickshell.Services.Pipewire
import "BarStyle.js" as BarStyle

Card {
    id: card
    required property bool input
    required property BarPopup panel
    required property PwNode device
    required property list<PwNode> devices
    property var profiles: []
    signal profileSelected(string card, string profile)

    theme: card.panel.theme
    Layout.fillWidth: true
    padding: 10
    implicitHeight: deviceContent.implicitHeight + 2 * padding

    ColumnLayout {
        id: deviceContent
        anchors.fill: parent
        spacing: 3

        AudioDevicePicker {
            panel: card.panel
            input: card.input
            label: card.input ? "Input" : "Output"
            device: card.device
            devices: card.devices
            profiles: card.profiles
            onDeviceSelected: target => {
                if (card.input)
                    Pipewire.preferredDefaultAudioSource = target;
                else
                    Pipewire.preferredDefaultAudioSink = target;
            }
            onProfileSelected: (targetCard, targetProfile) => card.profileSelected(targetCard, targetProfile)
        }
        AudioVolumeRow {
            theme: card.panel.theme
            node: card.device
            title: card.input ? "input" : "output"
            icon: card.input ? BarStyle.icons.microphone : BarStyle.icons.volumeHigh
            muteIcon: card.input ? BarStyle.icons.microphoneOff : BarStyle.icons.volumeMute
        }
        MicMeter {
            visible: card.input && !!card.device
            Layout.fillWidth: true
            Layout.topMargin: 3
            theme: card.panel.theme
            source: card.input ? card.device : null
            monitoring: card.input && card.panel.visible
        }
    }
}
