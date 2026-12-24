import SwiftUI
import GooglyShared

/// Widths of the columns the user can drag. The chosen width is kept; a narrow window only shows less of it.
enum ColumnWidth {
    static let sidebar = (key: "workspaceSidebarWidth", standard: 256.0, range: 224.0...420.0)
    static let meetingRail = (key: "meetingRailWidth", standard: 332.0, range: 280.0...560.0)
    /// What the middle of the window keeps, however wide the columns are.
    static let content = 480.0

    static func fitting(_ width: Double, in range: ClosedRange<Double>, available: Double) -> Double {
        min(max(width, range.lowerBound), max(range.lowerBound, min(range.upperBound, available - content)))
    }
}

/// The line between two columns: drag it to resize, double-click it for the standard width.
struct ColumnDivider: View {
    let title: String
    /// The width as shown; a drag starts from here.
    let shown: Double
    @Binding var width: Double
    let standard: Double
    let range: ClosedRange<Double>
    /// Room for the column and the content beside it.
    let available: Double
    /// The side of its column the line is on.
    var edge: HorizontalEdge = .trailing
    @State private var start: Double?
    @State private var hovering = false

    var body: some View {
        Rectangle()
            .fill(hovering || start != nil ? Theme.accentLight : Theme.line)
            .frame(width: 1)
            .overlay {
                ColumnHandle(
                    onHover: { hovering = $0 },
                    onDrag: { moved in
                        let from = start ?? shown
                        start = from
                        width = ColumnWidth.fitting(from + (edge == .trailing ? moved : -moved), in: range, available: available)
                    },
                    onEnd: { start = nil },
                    onReset: { width = standard }
                )
                .frame(width: 9)
            }
            .zIndex(1)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .help("Ziehen ändert die Breite, Doppelklick setzt sie zurück")
            .accessibilityElement()
            .accessibilityLabel(title)
            .accessibilityValue("\(Int(shown)) Punkte")
            .accessibilityAdjustableAction { direction in
                width = ColumnWidth.fitting(shown + (direction == .increment ? 20 : -20), in: range, available: available)
            }
    }
}

/// The grip is a plain AppKit view: it reacts to the first click in a window that isn't in front, shows the
/// resize pointer over the views beside it, and never moves the window where it crosses the title bar.
private struct ColumnHandle: NSViewRepresentable {
    var onHover: (Bool) -> Void
    var onDrag: (Double) -> Void
    var onEnd: () -> Void
    var onReset: () -> Void

    func makeNSView(context: Context) -> Grip { Grip() }
    func updateNSView(_ view: Grip, context: Context) { view.handle = self }

    final class Grip: NSView {
        var handle: ColumnHandle?
        private var startX: CGFloat?

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .cursorUpdate, .activeInActiveApp, .inVisibleRect], owner: self))
        }

        private var pointer: NSCursor {
            if #available(macOS 15, *) { .columnResize } else { .resizeLeftRight }
        }
        override func resetCursorRects() { addCursorRect(bounds, cursor: pointer) }
        override func cursorUpdate(with event: NSEvent) { pointer.set() }
        override func mouseEntered(with event: NSEvent) { handle?.onHover(true) }
        override func mouseExited(with event: NSEvent) { handle?.onHover(false) }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { startX = nil; handle?.onReset() } else { startX = event.locationInWindow.x }
        }
        override func mouseDragged(with event: NSEvent) {
            guard let startX else { return }
            handle?.onDrag(event.locationInWindow.x - startX)
        }
        override func mouseUp(with event: NSEvent) {
            startX = nil
            handle?.onEnd()
        }
    }
}
