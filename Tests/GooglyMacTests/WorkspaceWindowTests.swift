import XCTest
import AppKit
import GooglyShared
@testable import GooglyMac

/// The content reaches into the title bar: its buttons there still have to get their clicks.
@MainActor
final class WorkspaceWindowTests: XCTestCase {
    private func openWindow(inWidth width: CGFloat? = nil) async throws -> (NSWindow, WorkspaceWindow) {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bluey-window-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let controller = WorkspaceWindow(store: WorkspaceStore(folder: folder))
        controller.keepsDockIcon = true
        controller.show(tab: .chat, inBack: true)
        let window = try XCTUnwrap(NSApp.windows.first { $0.windowNumber == controller.windowNumber })
        if let width { window.setContentSize(NSSize(width: width, height: 700)) }
        try await Task.sleep(for: .milliseconds(600))
        return (window, controller)
    }

    private func send(_ type: NSEvent.EventType, to window: NSWindow, x: CGFloat, fromTop y: CGFloat, clicks: Int = 1) async throws {
        window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: window.frame.height - y), modifierFlags: [],
                                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                          context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)))
        try await Task.sleep(for: .milliseconds(60))
    }

    private func keep(_ keys: String...) {
        let before = keys.map { ($0, UserDefaults.standard.object(forKey: $0)) }
        addTeardownBlock { for (key, value) in before { UserDefaults.standard.set(value, forKey: key) } }
    }

    func testButtonsInTheTitleBarGetClicks() async throws {
        let key = "workspaceSidebar"
        keep(key)
        UserDefaults.standard.set(true, forKey: key)
        let (window, _) = try await openWindow()
        defer { window.close() }

        // The sidebar button sits right of the traffic lights, in the middle of the 52 pt bar.
        for (visible, message) in [(false, "The sidebar button hides the sidebar"), (true, "…and brings it back")] {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { try await send(type, to: window, x: 94, fromTop: 26) }
            try await Task.sleep(for: .milliseconds(120))
            XCTAssertEqual(UserDefaults.standard.bool(forKey: key), visible, message)
        }
    }

    func testSidebarCanBeDraggedWiderAndNarrower() async throws {
        let key = ColumnWidth.sidebar.key
        keep(key, "workspaceSidebar")
        UserDefaults.standard.set(true, forKey: "workspaceSidebar")
        UserDefaults.standard.set(256.0, forKey: key)
        let (window, _) = try await openWindow(inWidth: 1100)
        defer { window.close() }

        func drag(from: CGFloat, to: CGFloat) async throws -> Double {
            try await send(.leftMouseDown, to: window, x: from, fromTop: 400)
            for step in 1...6 { try await send(.leftMouseDragged, to: window, x: from + (to - from) * CGFloat(step) / 6, fromTop: 400) }
            try await send(.leftMouseUp, to: window, x: to, fromTop: 400)
            return UserDefaults.standard.double(forKey: key)
        }
        let wide = try await drag(from: 256, to: 336)
        XCTAssertEqual(wide, 336, accuracy: 2)
        let widest = try await drag(from: 336, to: 900)
        XCTAssertEqual(widest, ColumnWidth.sidebar.range.upperBound, accuracy: 0.5)
        let narrowest = try await drag(from: 420, to: 40)
        XCTAssertEqual(narrowest, ColumnWidth.sidebar.range.lowerBound, accuracy: 0.5)
        XCTAssertNotEqual(ColumnWidth.sidebar.range.lowerBound, ColumnWidth.sidebar.standard)
        for clicks in [1, 2] {
            try await send(.leftMouseDown, to: window, x: ColumnWidth.sidebar.range.lowerBound, fromTop: 400, clicks: clicks)
            try await send(.leftMouseUp, to: window, x: ColumnWidth.sidebar.range.lowerBound, fromTop: 400, clicks: clicks)
        }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(UserDefaults.standard.double(forKey: key), ColumnWidth.sidebar.standard, "A double-click resets the width")
    }

    func testColumnsLeaveRoomForTheContent() {
        let range = ColumnWidth.sidebar.range
        XCTAssertEqual(ColumnWidth.fitting(400, in: range, available: 1200), 400)
        XCTAssertEqual(ColumnWidth.fitting(400, in: range, available: 760), 280)
        XCTAssertEqual(ColumnWidth.fitting(400, in: range, available: 300), range.lowerBound)
    }
}
