import AppKit
import XCTest

@testable import meatproxy

final class Integration: XCTestCase {
    @MainActor func testCodex() async throws {
        guard ProcessInfo.processInfo.environment["MEATPROXY_LIVE_TEST"] == "1" else {
            throw XCTSkip("Set MEATPROXY_LIVE_TEST=1 to use the signed-in Codex account with a synthetic image.")
        }
        let desktop = TestDesktop()
        let session = Session(desktop: desktop)
        defer {
            session.end()
            session.codex.close()
        }
        session.connect()
        for _ in 0..<300 where session.connecting { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(session.connected, session.authError)
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1280, pixelsHigh: 800,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 1280, height: 800).fill()
        NSColor.systemBlue.setFill()
        NSBezierPath(roundedRect: NSRect(x: 840, y: 200, width: 120, height: 80), xRadius: 12, yRadius: 12)
            .fill()
        NSGraphicsContext.restoreGraphicsState()
        let jpeg = rep.representation(using: .jpeg, properties: [:])!
        desktop.synthetic = Frame(
            image: "data:image/jpeg;base64," + jpeg.base64EncodedString(), width: 1280, height: 800,
            application: "Demo", pid: 0, display: 1, bounds: CGRect(x: 0, y: 0, width: 1280, height: 800))
        session.tier = ProcessInfo.processInfo.environment["MEATPROXY_TEST_TIER"] ?? "default"
        let begin = Date()
        session.submit("Mark the center of the blue button with a single mark action, then reply done.")
        for _ in 0..<700 where session.busy { try await Task.sleep(for: .milliseconds(50)) }
        print(
            "First action:", session.elapsed, "Completion:", Date().timeIntervalSince(begin), "s",
            session.message)
        XCTAssertFalse(session.busy)
        XCTAssertEqual(desktop.received.count, 1)
        XCTAssertEqual(desktop.received.first?.op, .mark)
        XCTAssertTrue((840...960).contains(desktop.received.first?.x ?? -1))
        XCTAssertTrue((520...600).contains(desktop.received.first?.y ?? -1))
    }
}
