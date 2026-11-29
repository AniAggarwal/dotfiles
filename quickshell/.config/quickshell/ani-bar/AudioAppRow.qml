import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Services.Pipewire
import Quickshell.Widgets
import "BarStyle.js" as BarStyle

ColumnLayout {
    id: app
    required property BarPopup panel
    required property list<PwNode> outputs
    required property var playbackLinks
    required property PwNode stream
    readonly property BarState theme: panel.theme
    readonly property var props: stream?.properties ?? ({})
    readonly property string title: props["application.name"] || stream?.description || stream?.name || "Audio stream"
    readonly property PwNode output: playbackLinks.find(group =>
        group.source === app.stream && app.outputs.includes(group.target))?.target ?? null
    property PwNode requestedOutput
    property string routeError: ""

    Layout.fillWidth: true
    spacing: 3

    onOutputChanged: {
        if (output)
            routeError = "";
        if (output === requestedOutput)
            requestedOutput = null;
    }

    Process {
        id: route
        onExited: (code, status) => {
            if (status !== 0 || code !== 0) {
                app.requestedOutput = null;
                app.routeError = "Couldn’t switch output";
            }
        }
    }

    Timer {
        interval: 2000
        running: !!app.requestedOutput
        onTriggered: {
            app.requestedOutput = null;
            app.routeError = "Couldn’t switch output";
        }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: 9

        Rectangle {
            Layout.preferredWidth: 32
            Layout.preferredHeight: 32
            radius: 9
            color: Qt.alpha(app.theme.foreground, 0.07)

            IconImage {
                id: appIcon
                anchors.centerIn: parent
                implicitSize: 20
                readonly property string iconName: app.props["application.icon-name"] || app.props["application.process.binary"] || ""
                source: iconName ? Quickshell.iconPath(iconName, true) : ""
            }
            Icon {
                anchors.centerIn: parent
                visible: !appIcon.source || appIcon.status !== Image.Ready
                text: "󰎆"
                size: 15
                color: app.theme.accent
            }
        }
        ColumnLayout {
            Layout.fillWidth: true
            spacing: 0

            PanelText {
                Layout.fillWidth: true
                text: app.title
                color: app.theme.foreground
                font.weight: Font.DemiBold
                elide: Text.ElideRight
            }
            PanelText {
                Layout.fillWidth: true
                text: app.requestedOutput ? "Switching output…" : app.routeError
                    || (app.output ? app.output.description || app.output.name : "No output connected")
                color: app.routeError ? app.theme.foreground : app.theme.secondary
                font.pixelSize: BarStyle.popupFontSize - 2
                elide: Text.ElideRight
            }
        }
        AudioDevicePicker {
            panel: app.panel
            label: "Output for " + app.title
            compact: true
            device: app.output
            devices: app.outputs
            enabled: count > 0 && !route.running && !app.requestedOutput && app.props["node.dont-move"] !== "true"
            onDeviceSelected: target => {
                app.routeError = "";
                if (target === app.output)
                    return;
                app.requestedOutput = target;
                route.command = ["pw-metadata", "-n", "default", String(app.stream.id), "target.object", target.name, "Spa:String"];
                route.running = true;
            }
        }
    }
    AudioVolumeRow {
        theme: app.theme
        node: app.stream
        title: app.title
        icon: BarStyle.icons.volumeHigh
    }
}
