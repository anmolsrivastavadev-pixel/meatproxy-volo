import Foundation

struct ScreenResult {
    let frame: Frame
    let report: String
}

enum DesktopChange: Error {
    case lostFocus
    case unavailableApp
}

/// Owns the perception/action cycle for a single user instruction. All retries observe
/// the new screen. A partially completed batch is never blindly re-run.
@MainActor final class ComputerLoop {
    private let desktop: Desktop
    private var previous = [Action]()
    private var unchanged = false
    private var retries = 0
    private var calls = 0
    private var noEffect = 0
    private var waiting = 0

    init(_ desktop: Desktop) { self.desktop = desktop }

    func observe() async throws -> Frame {
        for attempt in 0..<4 {
            try Task.checkCancellation()
            do { return try await desktop.capture() } catch DesktopChange.lostFocus where attempt < 3 {
                try await Task.sleep(for: .milliseconds(75))
            }
        }
        throw Problem("The active app keeps changing.")
    }

    private func failure(_ text: String, completed: Int, total: Int) async throws -> ScreenResult {
        retries += 1
        guard retries <= 3 else { throw Problem("No progress after three retries. " + text) }
        let current = try await observe()
        return ScreenResult(
            frame: current,
            report:
                "Only \(completed) of \(total) actions ran. \(text) Inspect this new screen. Continue the original task from here using a different approach. Do not duplicate completed steps."
        )
    }

    func run(
        _ actions: [Action], from shot: Frame, slow: Bool,
        progress: (String) -> Void, passThrough: (Bool) -> Void
    ) async throws -> ScreenResult {
        try Task.checkCancellation()
        calls += 1
        guard calls <= 48 else { throw Problem("Stopped after 48 action sequences.") }
        let passive = actions.allSatisfy(\.annotationOnly)
        waiting = passive ? waiting + 1 : 0
        guard waiting <= 6 else { throw Problem("The app did not respond after six checks.") }
        if unchanged && actions == previous && !passive {
            return try await failure(
                "The screen did not change. Skipped the duplicate sequence.", completed: 0, total: actions.count)
        }
        var completed = 0
        do {
            for action in actions {
                try Task.checkCancellation()
                progress(action.description)
                // Never pass clicks through the Stop button during waits, typing or observation.
                let pointer = [.click, .rightClick, .doubleClick, .drag, .move, .scroll].contains(action.op)
                if pointer { passThrough(true) }
                defer { if pointer { passThrough(false) } }
                if action.op != .observe {
                    try await desktop.perform(action, frame: shot, slow: slow)
                }
                completed += 1
                if !action.annotationOnly { try await Task.sleep(for: .milliseconds(slow ? 210 : 30)) }
            }
        } catch DesktopChange.lostFocus {
            return try await failure("The active window changed.", completed: completed, total: actions.count)
        } catch DesktopChange.unavailableApp {
            return try await failure(
                "App not found. Use an available app.", completed: completed, total: actions.count)
        }
        try Task.checkCancellation()
        if actions.allSatisfy({ $0.op == .mark }) {
            return ScreenResult(frame: shot, report: "Marks displayed. They are excluded from screenshots.")
        }
        progress("Checking the result")
        if !passive { try await Task.sleep(for: .milliseconds(actions.last?.op == .open ? 125 : 45)) }
        var next = try await observe()
        // Some apps render asynchronously after an input. Give the UI time to change
        // locally instead of consuming another remote turn just to wait.
        if !passive && next.matches(shot) {
            try await Task.sleep(for: .milliseconds(155))
            next = try await observe()
        }
        try Task.checkCancellation()
        let same = next.matches(shot)
        if !passive {
            previous = actions
            unchanged = same
            noEffect = same ? noEffect + 1 : 0
            guard noEffect <= 4 else { throw Problem("Stopped because the screen did not change.") }
        } else if !same {
            unchanged = false
        }
        if !same { retries = 0 }
        let note =
            same
            ? "No visible change. Check focus/loading and change strategy. Do not repeat side effects."
            : "Screen updated. Check the result and continue any remaining steps."
        return ScreenResult(frame: next, report: "Ran \(completed) actions. " + note)
    }
}

extension Frame {
    fileprivate func matches(_ other: Frame) -> Bool {
        pid == other.pid && display == other.display && bounds == other.bounds && image == other.image
    }
}
