import QtQuick
import QtQuick.Layouts
import "BarStyle.js" as BarStyle

ColumnLayout {
    id: editor

    required property BarState theme
    property int start: 70
    property int end: 80
    spacing: 8

    component Endpoint: ColumnLayout {
        id: row

        required property string title
        required property int percent
        required property int minimum
        required property int maximum
        signal edited(int percent)

        Layout.fillWidth: true
        spacing: 1

        function adjust(value) {
            edited(BarStyle.clamp(Math.round(value), minimum, maximum));
            slider.value = percent;
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 2
            PanelText {
                Layout.fillWidth: true
                text: row.title
                color: editor.theme.secondary
            }
            PanelButton {
                theme: editor.theme
                label: "−"
                hint: "Decrease " + row.title
                enabled: row.percent > row.minimum
                opacity: enabled ? 1 : 0.3
                onActivated: row.adjust(row.percent - 1)
            }
            PanelText {
                Layout.preferredWidth: 44
                horizontalAlignment: Text.AlignHCenter
                text: row.percent + "%"
                font.features: { "tnum": 1 }
                font.weight: Font.DemiBold
                color: editor.theme.foreground
            }
            PanelButton {
                theme: editor.theme
                label: "+"
                hint: "Increase " + row.title
                enabled: row.percent < row.maximum
                opacity: enabled ? 1 : 0.3
                onActivated: row.adjust(row.percent + 1)
            }
        }

        ControlSlider {
            id: slider
            Layout.fillWidth: true
            theme: editor.theme
            Accessible.name: row.title
            from: 50
            to: 100
            stepSize: 1
            snapMode: ControlSlider.SnapAlways
            Binding on value { value: row.percent; when: !slider.pressed; restoreMode: Binding.RestoreNone }
            onMoved: row.adjust(value)
        }
    }

    Endpoint {
        title: "Resume below"
        percent: editor.start
        minimum: 50
        maximum: editor.end - 5
        onEdited: value => editor.start = value
    }
    Endpoint {
        title: "Stop at"
        percent: editor.end
        minimum: editor.start + 5
        maximum: 100
        onEdited: value => editor.end = value
    }
}
