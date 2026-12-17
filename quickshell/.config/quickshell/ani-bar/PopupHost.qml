import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland
import "BarStyle.js" as BarStyle

// One surface per screen that hosts every dropdown of that screen's bar, and the controller that
// decides which one is open. It spans the bar's width and never moves or resizes, so nothing waits
// on the compositor mid-animation; a single glass frame is drawn inside it:
//
//   open    the chip's glass grows straight out of the bar into the panel, content fades in
//   swap    moving to another chip morphs the same frame from one panel to the next
//   close   the frame shrinks back into its chip and fades
//
// Children are BarPopup items. At most one is open.
PanelWindow {
    id: host

    required property BarState theme
    required property PanelWindow bar
    default property alias popups: stage.data

    // The open popup and the chip it belongs to. Null as soon as it starts closing.
    property BarPopup current
    property Item anchor
    property bool pinned: false
    // Pinned from the keyboard (a keybind), with the pointer elsewhere. Only then does the popup
    // take a focus grab, so a click anywhere else closes it. Hyprland's grab holds on to the
    // pointer and never tells the popup it left, so a popup pinned with the pointer closes on
    // leaving instead, like a peek, and takes the keyboard directly.
    property bool grabbed: false
    readonly property bool busy: expand.running || morph.running || collapse.running
    readonly property bool settled: visible && !!current && !busy
    readonly property bool hoverWithin: hover.hovered || !!current?.hoveredChildMenu
    readonly property real panelY: bar.height + BarStyle.popupGap
    readonly property real padX: current ? Math.round(current.panelWidth * BarStyle.popupHoverPad) : 0
    readonly property real padY: current ? Math.round(heightOf(current) * BarStyle.popupHoverPad) : 0
    readonly property real maskLeft: current ? Math.max(0, current.panelX - padX) : 0
    readonly property real maskRight: current ? Math.min(width, current.panelX + current.panelWidth + padX) : 0

    // The popup whose content is on screen: `current`, or the one fading out.
    property BarPopup showing
    property BarPopup pending
    property Item pendingAnchor

    // Frame geometry. Animated while opening, swapping and closing; follows the panel otherwise.
    property rect origin: Qt.rect(0, 0, 0, 0)
    property real frameX: 0
    property real frameY: 0
    property real frameW: 0
    property real frameH: 0
    property real frameRadius: BarStyle.radius.chip
    // 0 = pill glass, 1 = panel glass.
    property real depth: 0
    property bool following: false
    property real toX: 0
    property real toW: 0
    property real toH: 0

    function rectOf(item) {
        const point = item.mapToItem(null, 0, 0);
        return Qt.rect(point.x, point.y, item.width, item.height);
    }

    function heightOf(popup) {
        return Math.min(popup.panelHeight, BarStyle.popupMaxHeight);
    }

    function insidePanel(point) {
        return !!current
            && point.x >= current.panelX && point.x <= current.panelX + current.panelWidth
            && point.y >= panelY && point.y <= panelY + heightOf(current);
    }

    function stopTimers() {
        hoverOpen.stop();
        hoverClose.stop();
        pending = null;
        pendingAnchor = null;
    }

    // Stops the frame where it is; bindings and Behaviors let go of it.
    function freeze() {
        following = false;
        expand.stop();
        morph.stop();
        collapse.stop();
        frameX = frameX;
        frameY = frameY;
        frameW = frameW;
        frameH = frameH;
    }

    function follow() {
        following = true;
        frameX = Qt.binding(() => host.current ? host.current.panelX : 0);
        frameW = Qt.binding(() => host.current ? host.current.panelWidth : 0);
        frameH = Qt.binding(() => host.current ? host.heightOf(host.current) : 0);
        frameY = panelY;
    }

    // Puts `popup` on screen for the chip at `rect`, replacing whatever was showing.
    function present(popup, item, rect) {
        if (showing && showing !== popup) {
            showing.shown = false;
            showing.anchorItem = null;
        }
        if (!popup.shown)
            popup.opacity = 0;
        popup.anchorItem = item;
        popup.origin = rect;
        popup.shown = true;
        showing = popup;
    }

    function show(target, item, pin) {
        stopTimers();
        if (current === target && anchor === item) {
            if (pin && target.pinnable && !pinned) {
                pinned = true;
                grabbed = !item.hovered && !hoverWithin;
            }
            return;
        }
        const rect = rectOf(item);
        const wasVisible = visible;
        freeze();
        current = target;
        anchor = item;
        origin = rect;
        pinned = !!pin && target.pinnable;
        grabbed = pinned && !item.hovered && !hoverWithin;

        if (!wasVisible) {
            present(target, item, rect);
            target.opacity = 0;
            frameX = rect.x;
            frameY = rect.y;
            frameW = rect.width;
            frameH = rect.height;
            frameRadius = Math.min(rect.height / 2, BarStyle.radius.pill);
            depth = 0;
            frame.opacity = 1;
            toX = target.panelX;
            toW = target.panelWidth;
            toH = heightOf(target);
            visible = true;
            expand.restart();
            return;
        }

        // Already on screen (maybe mid-close): carry the frame over to the new panel.
        const same = showing === target && showing.anchorItem === item;
        swapContent.incoming = target;
        swapContent.incomingAnchor = item;
        swapContent.incomingRect = rect;
        swapContent.fadeOut = !same && !!showing;
        if (!showing)
            present(target, item, rect);
        toW = target.panelWidth;
        toH = heightOf(target);
        toX = BarStyle.clamp(rect.x + (rect.width - toW) * (target.centered ? 0.5 : 1), 0, Math.max(0, bar.width - toW));
        morph.restart();
    }

    function close() {
        stopTimers();
        if (!visible || collapse.running)
            return;
        freeze();
        // Collapse into where the chip is now; it may have moved since the popup opened.
        if (anchor && anchor.visible)
            origin = rectOf(anchor);
        current = null;
        anchor = null;
        pinned = false;
        grabbed = false;
        collapse.restart();
    }

    // Click: pin the popup, or close it if it is already pinned to this chip.
    function toggle(target, item) {
        if (current === target && anchor === item && pinned)
            close();
        else
            show(target, item, true);
    }

    // Hover: peek after a short delay. While a popup is open, pinned or not, moving to another
    // chip switches at once, like a menu bar, and leaving both chip and popup closes it.
    function hover(target, item, hovered) {
        if (hovered) {
            hoverClose.stop();
            if (current === target && anchor === item)
                return;
            if (current) {
                show(target, item, false);
                return;
            }
            pending = target;
            pendingAnchor = item;
            hoverOpen.restart();
        } else {
            if (pendingAnchor === item) {
                hoverOpen.stop();
                pending = null;
                pendingAnchor = null;
            }
            if (anchor === item && current)
                hoverClose.restart();
        }
    }

    visible: false
    color: "transparent"
    screen: bar.screen
    anchors { top: true; left: true; right: true }
    margins { top: bar.margins.top; left: bar.margins.left; right: bar.margins.right }
    implicitHeight: panelY + BarStyle.popupMaxHeight
        + Math.max(BarStyle.popupSlack, Math.ceil(BarStyle.popupMaxHeight * BarStyle.popupHoverPad))
    exclusionMode: ExclusionMode.Ignore
    // Input goes to where the panel will be plus a 10% hover margin (bridging popupGap up to the
    // bar) so straying slightly outside does not close it. The bar itself stays uncovered.
    mask: Region {
        x: host.maskLeft
        y: host.bar.height
        width: host.current ? Math.max(0, host.maskRight - host.maskLeft) : 0
        height: host.current ? (host.panelY - host.bar.height) + host.heightOf(host.current) + host.padY : 0
    }
    WlrLayershell.namespace: "ani-bar-popup"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: !pinned ? WlrKeyboardFocus.None
        : grabbed ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.Exclusive

    onPinnedChanged: if (pinned && current) current.forceActiveFocus()
    onCurrentChanged: if (pinned && current) current.forceActiveFocus()
    Component.onCompleted: {
        for (const child of stage.children)
            if (child instanceof BarPopup)
                child.host = host;
    }

    HyprlandFocusGrab {
        windows: [host, host.bar]
        active: host.visible && host.grabbed
        onCleared: host.close()
    }

    Timer {
        id: hoverOpen
        interval: 140
        onTriggered: if (host.pending && host.pendingAnchor?.hovered)
            host.show(host.pending, host.pendingAnchor, false)
    }

    Timer {
        id: hoverClose
        interval: 220
        onTriggered: {
            // A drag that strays outside (a slider) closes nothing until the button is let go.
            if (!host.current || host.hoverWithin || host.anchor?.hovered || pressing.active)
                return;
            host.close();
        }
    }

    onHoverWithinChanged: {
        if (hoverWithin)
            hoverClose.stop();
        else if (current)
            hoverClose.restart();
    }

    component FrameMotion: NumberAnimation {
        target: host
        duration: BarStyle.motion.morph
        easing.type: Easing.OutBack
        easing.overshoot: 1.1
    }

    // One motion: the chip's glass grows straight out of the bar into the panel, and the content
    // fades in as it lands.
    SequentialAnimation {
        id: expand
        ParallelAnimation {
            NumberAnimation { target: host; property: "frameY"; to: host.panelY; duration: BarStyle.motion.open; easing.type: Easing.OutCubic }
            FrameMotion { property: "frameX"; to: host.toX; duration: BarStyle.motion.open; easing.overshoot: 0.6 }
            FrameMotion { property: "frameW"; to: host.toW; duration: BarStyle.motion.open; easing.overshoot: 0.6 }
            FrameMotion { property: "frameH"; to: host.toH; duration: BarStyle.motion.open; easing.overshoot: 0.6 }
            NumberAnimation { target: host; property: "frameRadius"; to: BarStyle.radius.popup; duration: BarStyle.motion.open; easing.type: Easing.OutCubic }
            NumberAnimation { target: host; property: "depth"; to: 1; duration: BarStyle.motion.open; easing.type: Easing.OutCubic }
            SequentialAnimation {
                PauseAnimation { duration: BarStyle.motion.open * 0.35 }
                NumberAnimation { target: host.current; property: "opacity"; to: 1; duration: BarStyle.motion.normal; easing.type: Easing.OutCubic }
            }
        }
        ScriptAction { script: host.follow() }
    }

    // From wherever the frame is (another panel, or part-way through closing) to the new panel.
    ParallelAnimation {
        id: morph
        NumberAnimation { target: host; property: "frameY"; to: host.panelY; duration: BarStyle.motion.swap; easing.type: Easing.OutCubic }
        FrameMotion { property: "frameX"; to: host.toX; duration: BarStyle.motion.swap; easing.overshoot: 0.7 }
        FrameMotion { property: "frameW"; to: host.toW; duration: BarStyle.motion.swap; easing.overshoot: 0.7 }
        FrameMotion { property: "frameH"; to: host.toH; duration: BarStyle.motion.swap; easing.overshoot: 0.7 }
        NumberAnimation { target: host; property: "frameRadius"; to: BarStyle.radius.popup; duration: BarStyle.motion.swap; easing.type: Easing.OutCubic }
        NumberAnimation { target: host; property: "depth"; to: 1; duration: BarStyle.motion.swap }
        NumberAnimation { target: frame; property: "opacity"; to: 1; duration: BarStyle.motion.fast }
        SequentialAnimation {
            id: swapContent
            property BarPopup incoming
            property Item incomingAnchor
            property rect incomingRect
            property bool fadeOut: false
            NumberAnimation {
                target: host.showing
                property: "opacity"
                to: swapContent.fadeOut ? 0 : host.showing?.opacity ?? 0
                duration: swapContent.fadeOut ? BarStyle.motion.fast * 0.6 : 0
                easing.type: Easing.OutCubic
            }
            ScriptAction { script: host.present(swapContent.incoming, swapContent.incomingAnchor, swapContent.incomingRect) }
            NumberAnimation { target: swapContent.incoming; property: "opacity"; to: 1; duration: BarStyle.motion.normal; easing.type: Easing.OutCubic }
        }
        onFinished: host.follow()
    }

    SequentialAnimation {
        id: collapse
        NumberAnimation { target: host.showing; property: "opacity"; to: 0; duration: BarStyle.motion.fast * 0.5; easing.type: Easing.OutCubic }
        // The reverse of opening, in one motion: straight back into the chip, fading as it lands.
        ParallelAnimation {
            NumberAnimation { target: host; property: "frameX"; to: host.origin.x; duration: BarStyle.motion.shrink; easing.type: Easing.OutCubic }
            NumberAnimation { target: host; property: "frameY"; to: host.origin.y; duration: BarStyle.motion.shrink; easing.type: Easing.OutCubic }
            NumberAnimation { target: host; property: "frameW"; to: host.origin.width; duration: BarStyle.motion.shrink; easing.type: Easing.OutCubic }
            NumberAnimation { target: host; property: "frameH"; to: host.origin.height; duration: BarStyle.motion.shrink; easing.type: Easing.OutCubic }
            NumberAnimation { target: host; property: "frameRadius"; to: Math.min(host.origin.height / 2, BarStyle.radius.pill); duration: BarStyle.motion.shrink; easing.type: Easing.OutCubic }
            NumberAnimation { target: host; property: "depth"; to: 0; duration: BarStyle.motion.shrink }
            SequentialAnimation {
                PauseAnimation { duration: BarStyle.motion.shrink * 0.55 }
                NumberAnimation { target: frame; property: "opacity"; to: 0; duration: BarStyle.motion.shrink * 0.45; easing.type: Easing.InCubic }
            }
        }
        ScriptAction {
            script: {
                if (host.showing) {
                    host.showing.shown = false;
                    host.showing.anchorItem = null;
                    host.showing = null;
                }
                host.visible = false;
            }
        }
    }

    // A settled panel that changes size (a list loads, a section unfolds) glides to it.
    Behavior on frameH { enabled: host.following; NumberAnimation { duration: BarStyle.motion.normal; easing.type: Easing.OutCubic } }
    Behavior on frameW { enabled: host.following; NumberAnimation { duration: BarStyle.motion.normal; easing.type: Easing.OutCubic } }
    Behavior on frameX { enabled: host.following; NumberAnimation { duration: BarStyle.motion.normal; easing.type: Easing.OutCubic } }

    Item {
        anchors.fill: parent
        // Key events bubble here from the focused popup; a Shortcut object crashes Qt on teardown.
        Keys.onEscapePressed: host.close()

        HoverHandler { id: hover }

        PointHandler {
            id: pressing
            acceptedButtons: Qt.AllButtons
            onActiveChanged: if (!active && host.current && !host.hoverWithin && !host.anchor?.hovered)
                hoverClose.restart()
        }

        // Passive: pins on a press inside the panel; closes on a press in the outer hover margin.
        PointHandler {
            acceptedButtons: Qt.AllButtons
            enabled: !!host.current
            onActiveChanged: {
                if (!active || !host.current)
                    return;
                if (!host.insidePanel(point.position))
                    host.close();
                else if (host.current.pinnable && !host.pinned)
                    host.pinned = true;
            }
        }

        Rectangle {
            id: frame
            x: host.frameX
            y: host.frameY
            width: host.frameW
            height: host.frameH
            radius: host.frameRadius
            color: Qt.alpha(host.theme.background, host.theme.pillAlpha + (host.theme.popupAlpha - host.theme.pillAlpha) * host.depth)
            border.color: Qt.alpha(host.theme.foreground, 0.12)
        }

        // Content is cut at the frame, so a panel that is still unfolding never shows past its glass.
        Item {
            x: host.frameX
            y: host.frameY
            width: host.frameW
            height: host.frameH
            clip: true

            Item {
                id: stage
                x: -host.frameX
                y: -host.frameY
                width: host.width
                height: host.height
            }
        }
    }
}
