pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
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
    // Inactive output profiles on ALSA cards (e.g. HDMI vs Analog Stereo Duplex on Built-in Audio).
    property var outputProfiles: []
    property string pendingProfileCard: ""
    property bool rereadCards: false

    panelWidth: 406
    panelHeight: Math.min(mixerContent.implicitHeight + 2 * padding, 510)

    function requestCardRefresh() {
        if (!visible)
            return;
        if (readCards.running)
            rereadCards = true;
        else
            cardsRefresh.restart();
    }

    function adoptPendingSink() {
        if (!pendingProfileCard)
            return;
        const match = outputs.find(node => node.properties?.["device.name"] === pendingProfileCard);
        if (match) {
            pendingProfileCard = "";
            pendingProfileTimer.stop();
            Pipewire.preferredDefaultAudioSink = match;
        }
    }

    function selectOutputProfile(card, profile) {
        pendingProfileCard = card;
        pendingProfileTimer.restart();
        switchProfile.command = ["pactl", "set-card-profile", card, profile];
        switchProfile.running = true;
    }

    onVisibleChanged: if (visible) requestCardRefresh()
    onOutputsChanged: {
        adoptPendingSink();
        requestCardRefresh();
    }

    Timer {
        id: cardsRefresh
        interval: 80
        onTriggered: if (mixer.visible && !readCards.running) readCards.running = true
    }

    Timer {
        id: pendingProfileTimer
        interval: 2500
        onTriggered: mixer.pendingProfileCard = ""
    }

    Process {
        id: readCards
        command: ["pactl", "-f", "json", "list", "cards"]
        stdout: StdioCollector {
            onStreamFinished: {
                let list = [];
                try {
                    list = JSON.parse(text);
                } catch (error) {
                    console.warn("audio: pactl cards:", error);
                    return;
                }
                const extra = [];
                for (const card of list) {
                    if (!card.name?.startsWith("alsa_card."))
                        continue;
                    const profiles = card.profiles || {};
                    const ports = card.ports || {};
                    const cardDesc = card.properties?.["device.description"] || card.name;
                    const activeOut = (card.active_profile || "").split("+")[0];
                    const seen = {};
                    for (const [portName, port] of Object.entries(ports)) {
                        if (port.availability === "not available")
                            continue;
                        const portProfiles = port.profiles || [];
                        const isInputPort = !portName.includes("output")
                            && portProfiles.some(p => (profiles[p]?.sinks ?? 0) === 0 && (profiles[p]?.sources ?? 0) > 0);
                        if (isInputPort)
                            continue;
                        const candidates = portProfiles
                            .filter(p => profiles[p]?.available && profiles[p].sinks > 0 && p !== "pro-audio")
                            .sort((a, b) => profiles[b].priority - profiles[a].priority);
                        if (!candidates.length)
                            continue;
                        const best = candidates[0];
                        if (best.split("+")[0] === activeOut || seen[best])
                            continue;
                        seen[best] = true;
                        const kind = /hdmi|displayport/i.test(best + " " + portName) ? "hdmi"
                            : /head(phone|set)/i.test((port.type || "") + " " + portName) ? "headphones" : "speaker";
                        const profDesc = (profiles[best].description || best).replace(/ Output(\s*\+.*)?$/, "");
                        extra.push({ name: cardDesc + " " + profDesc, card: card.name, profile: best, kind: kind });
                    }
                }
                mixer.outputProfiles = extra;
            }
        }
        onExited: if (mixer.rereadCards) {
            mixer.rereadCards = false;
            if (mixer.visible)
                cardsRefresh.restart();
        }
    }

    Process {
        id: switchProfile
        onExited: {
            mixer.adoptPendingSink();
            mixer.requestCardRefresh();
        }
    }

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
                profiles: mixer.outputProfiles
                onProfileSelected: (card, profile) => mixer.selectOutputProfile(card, profile)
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
