import SwiftUI
import XCTest

@testable import meatproxy

final class SendButtonTests: XCTestCase {
    @MainActor func testSendClickAfterReplacingMicrophone() async throws {
        _ = NSApplication.shared
        let session = Session(desktop: TestDesktop())
        let panel = FloatingBar(
            contentRect: NSRect(x: 0, y: 0, width: 464, height: 65),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: Composer(s: session, resize: { _ in }))
        panel.contentView = host
        defer { panel.orderOut(nil) }

        func findButton(_ view: NSView) -> SendButton.Control? {
            if let button = view as? SendButton.Control { return button }
            for child in view.subviews {
                if let button = findButton(child) { return button }
            }
            return nil
        }

        for _ in 0..<5 {
            session.message = ""
            session.draft = "stop"
            for _ in 0..<50 {
                host.layoutSubtreeIfNeeded()
                if findButton(host) != nil { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            let button = try XCTUnwrap(findButton(host))
            let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            XCTAssertTrue(host.hitTest(center) === button)
            // Deliver a click only to this test panel, without moving the system pointer.
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: center, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            }
            NSApp.postEvent(try event(.leftMouseUp), atStart: true)
            button.mouseDown(with: try event(.leftMouseDown))
            XCTAssertEqual(session.draft, "")
            XCTAssertEqual(session.message, "Stopped")
            try await Task.sleep(for: .milliseconds(40))
            host.layoutSubtreeIfNeeded()
            XCTAssertNil(findButton(host))
        }
    }
}
