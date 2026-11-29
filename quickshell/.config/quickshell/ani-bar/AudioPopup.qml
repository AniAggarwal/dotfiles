pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Services.Pipewire
import "BarStyle.js" as BarStyle

BarPopup {
    id: mixer

    readonly property PwNode sink: Pipewire.defaultAudioSink
    readonly property PwNode source: Pipewire.defaultAudioSource
    readonly property var outputs: Pipewire.nodes.values.filter(node => node.type === PwNodeType.AudioSink || node.type === PwNodeType.AudioDuplex)
    readonly property var inputs: Pipewire.nodes.values.filter(node => node.type === PwNodeType.AudioSource || node.type === PwNodeType.AudioDuplex)
    readonly property var streams: Pipewire.nodes.values.filter(node => node.type === PwNodeType.AudioOutStream && !!node.audio)
    readonly property var playbackLinks: visible && streams.length ? Pipewire.linkGroups.values : []

    panelWidth: 406
    panelHeight: Math.min(mixerContent.implicitHeight + 2 * padding, 510)

    PwObjectTracker {
        objects: mixer.visible ? [mixer.sink, mixer.source].filter(node => !!node).concat(mixer.streams) : []
    }

    Flickable {
        anchors.fill: parent
        contentHeight: mixerContent.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        ColumnLayout {
            id: mixerContent
            width: parent.width
            spacing: 8

            PopupHeader {
                theme: mixer.theme
                title: "Audio mixer"

                PanelButton {
                    theme: mixer.theme
                    icon: "󰒓"
                    label: "Advanced"
                    iconColor: mixer.theme.secondary
                    fontSize: BarStyle.popupFontSize - 1
                    onActivated: {
                        mixer.close();
                        Quickshell.execDetached(["pavucontrol"]);
                    }
                }
            }

            AudioDeviceCard {
                panel: mixer
                input: false
                device: mixer.sink
                devices: mixer.outputs
            }
            AudioDeviceCard {
                panel: mixer
                input: true
                device: mixer.source
                devices: mixer.inputs
            }

            PanelText {
                Layout.topMargin: 5
                text: "Applications"
                font.weight: Font.DemiBold
                color: mixer.theme.foreground
            }
            PanelText {
                visible: !mixer.streams.length
                text: "No active playback"
                color: mixer.theme.secondary
            }
            Card {
                theme: mixer.theme
                visible: mixer.streams.length > 0
                Layout.fillWidth: true
                padding: 10
                implicitHeight: appContent.implicitHeight + 2 * padding

                ColumnLayout {
                    id: appContent
                    anchors.fill: parent
                    spacing: 7

                    Repeater {
                        model: mixer.visible ? mixer.streams : []

                        ColumnLayout {
                            id: appEntry
                            required property PwNode modelData
                            required property int index
                            Layout.fillWidth: true
                            spacing: 7
                            Divider { theme: mixer.theme; visible: appEntry.index > 0 }
                            AudioAppRow {
                                panel: mixer
                                outputs: mixer.outputs
                                playbackLinks: mixer.playbackLinks
                                stream: appEntry.modelData
                            }
                        }
                    }
                }
            }
        }
    }
}
