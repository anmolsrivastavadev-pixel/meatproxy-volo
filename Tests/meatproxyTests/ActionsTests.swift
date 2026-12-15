import AppKit
import XCTest

@testable import meatproxy

final class ActionsTests: XCTestCase {
    let frame = ActionsTests.makeFrame()
    static func makeFrame() -> Frame {
        Frame(
            image: "", width: 1440, height: 900, application: "Demo", pid: 1, display: 1,
            bounds: CGRect(x: 0, y: 0, width: 1920, height: 1200))
    }
    func testCoordinates() throws {
        XCTAssertEqual(try frame.point(720, 450), CGPoint(x: 960, y: 600))
        XCTAssertThrowsError(try frame.point(1440, 0))
        XCTAssertThrowsError(try frame.point(-1, 15))
        XCTAssertThrowsError(try frame.point(nil, 15))
    }

    func testRejectWholeBatchBeforeFirstClick() {
        let good: JSON = ["op": "click", "x": 10, "y": 50]
        let bad: [JSON] = [
            ["op": "click", "x": 1440, "y": 30],
            ["op": "key", "value": "cmd+q"],
            ["op": "drag", "x": 2, "y": 2, "endX": 720, "endY": 901],
            ["op": "type", "value": "first\nsecond"],
            ["op": "scroll", "amount": 9000, "x": 1, "y": 1],
            ["op": "shell"], ["op": "open", "value": "Safari"], ["op": "wait", "amount": -20],
        ]
        for item in bad { XCTAssertThrowsError(try Action.parse(["actions": [good, item]], frame: frame)) }
        XCTAssertThrowsError(try Action.parse(["actions": Array(repeating: good, count: 11)], frame: frame))
        XCTAssertThrowsError(try Action.parse(["actions": []], frame: frame))
    }

    func testAllowedBatch() throws {
        let list: [JSON] = [["op": "key", "value": "cmd+f"], ["op": "type", "value": "Caffè ☕️"]]
        let plan = try Action.parse(["actions": list], frame: frame)
        XCTAssertEqual(plan.count, 2)
        XCTAssertEqual(plan[1].value, "Caffè ☕️")
    }

    func testExactLocalCommands() {
        XCTAssertEqual(Action.shortcut(" Apri Safari ")?.value, "Safari")
        XCTAssertEqual(Action.shortcut("Scorri giù")?.amount, -560)
        XCTAssertEqual(Action.shortcut("Apri Google")?.value, "Google")
        XCTAssertEqual(Action.shortcut("Apri Google Chrome")?.value, "Google Chrome")
        XCTAssertNil(Action.shortcut("Apri Google e cerca"))
        XCTAssertNil(Action.shortcut("Apri Safari e cerca"))
        XCTAssertNil(Action.shortcut("apri Terminale"))
        XCTAssertEqual(LabelRequest("Clicca su «Salva»")?.label, "Salva")
        XCTAssertNil(LabelRequest("clicca "))
    }

    func testLocalVision() async throws {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1440, pixelsHigh: 900,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 1440, height: 900).fill()
        ("Salva" as NSString).draw(
            at: CGPoint(x: 600, y: 200),
            withAttributes: [.font: NSFont.systemFont(ofSize: 24), .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        let pixels = try XCTUnwrap(rep.cgImage)
        for _ in 0...2 {
            let time = Date()
            let match = try await LabelRequest("Evidenzia Salva")?.find(in: pixels)
            print("Local OCR:", Int(Date().timeIntervalSince(time) * 1000), "ms")
            XCTAssertEqual(match?.op, .mark)
            XCTAssertTrue((600...680).contains(match?.x ?? -1))
            XCTAssertTrue((650...700).contains(match?.y ?? -1))
        }
    }

    @MainActor func testEscapeResetsSession() {
        let s = Session()
        var hidden = false
        s.hide = { hidden = true }
        s.draft = "test"
        s.keyEscape()
        XCTAssertFalse(hidden)
        s.keyEscape()
        XCTAssertTrue(hidden)
        XCTAssertTrue(s.draft.isEmpty)
    }
}

@MainActor final class TestDesktop: Desktop {
    var received = [Action]()
    var searched = [LocalSearch]()
    var onAction: (String) -> Void = { _ in }
    override func search(_ request: LocalSearch) async throws {
        searched.append(request)
        onAction(request.query)
    }
    var failAt: Int?
    var synthetic: Frame?
    override func capture() async throws -> Frame {
        guard let synthetic else { throw Problem("Missing test frame") }
        return synthetic
    }
    override func perform(_ action: Action, frame: Frame?, slow: Bool) async throws {
        if failAt == received.count {
            failAt = nil
            throw DesktopChange.lostFocus
        }
        received.append(action)
        onAction(action.description)
    }
}

final class ExecutionTests: XCTestCase {
    @MainActor func testAutomaticCommands() async throws {
        let mock = TestDesktop()
        let s = Session(desktop: mock)
        s.connected = true
        for command in ["Scroll down", "Scroll up"] {
            s.submit(command)
            for _ in 0..<50 where s.busy { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertFalse(s.busy)
        }
        XCTAssertEqual(mock.received.compactMap(\.amount), [-560, 560])
    }

    @MainActor func testInterruptedBatchAndDuplicateSuppression() async throws {
        let mock = TestDesktop()
        let frame = ActionsTests.makeFrame()
        mock.synthetic = frame
        mock.failAt = 1
        let loop = ComputerLoop(mock)
        let click = Action(op: .click, x: 100, y: 120)
        var pointerStates = [Bool]()
        let partial = try await loop.run(
            [click, click], from: frame, slow: false, progress: { _ in },
            passThrough: { pointerStates.append($0) })
        XCTAssertTrue(partial.report.contains("1 of 2"))
        XCTAssertEqual(pointerStates, [true, false, true, false])
        let first = try await loop.run(
            [click], from: frame, slow: false, progress: { _ in }, passThrough: { _ in })
        XCTAssertTrue(first.report.contains("No visible change"))
        let duplicate = try await loop.run(
            [click], from: frame, slow: false, progress: { _ in }, passThrough: { _ in })
        XCTAssertTrue(duplicate.report.contains("0 of 1"))
        XCTAssertEqual(mock.received, [click, click])
    }
}
