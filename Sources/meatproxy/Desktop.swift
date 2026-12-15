import AppKit
import ApplicationServices
import Carbon.HIToolbox
import ScreenCaptureKit
import SwiftUI

@MainActor class Desktop {
    private var filter: SCContentFilter?
    private var lastDisplay: CGDirectDisplayID?
    private var markers: [NSWindow] = []
    private let source = CGEventSource(stateID: .privateState)
    static let eventTag: Int64 = 0x564f_4c4f

    var front: NSRunningApplication? { NSWorkspace.shared.frontmostApplication }

    // A Dock launch or a settings window can leave meatproxy active, even though its
    // non-activating panel has resigned key status. Return focus to the visible app.
    func returnFocus() {
        guard front == nil || front?.processIdentifier == getpid() else { return }
        let info =
            CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [JSON] ?? []
        let candidate =
            info.lazy.compactMap { window -> NSRunningApplication? in
                guard window[kCGWindowLayer as String] as? Int == 0,
                    let pid = window[kCGWindowOwnerPID as String] as? Int32, pid != getpid(),
                    let app = NSRunningApplication(processIdentifier: pid),
                    app.activationPolicy == .regular, !app.isHidden,
                    app.bundleIdentifier != "com.apple.systempreferences"
                else { return nil }
                return app
            }.first ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        if let candidate {
            NSApp.yieldActivation(to: candidate)
            candidate.activate(from: .current, options: [])
        }
    }

    func waitForTarget() async throws {
        if front == nil || front?.processIdentifier == getpid() {
            returnFocus()
            for _ in 0..<20 {
                try await Task.sleep(for: .milliseconds(15))
                if front != nil && front?.processIdentifier != getpid() { break }
            }
        }
        try Task.checkCancellation()
    }

    func capture() async throws -> Frame {
        try await waitForTarget()
        guard CGPreflightScreenCaptureAccess() else { throw Problem("Allow screen recording for meatproxy.") }
        let display = CGMainDisplayID()
        let bounds = CGDisplayBounds(display)
        if filter == nil || display != lastDisplay {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let screen = content.displays.first(where: { $0.displayID == display }) else {
                throw Problem("Main display not found.")
            }
            let me = content.applications.filter { $0.processID == getpid() }
            filter = SCContentFilter(display: screen, excludingApplications: me, exceptingWindows: [])
            lastDisplay = display
        }
        let configuration = SCStreamConfiguration()
        let scale = min(1, 1440 / bounds.width, 1080 / bounds.height)
        configuration.width = Int(bounds.width * scale)
        configuration.height = Int(bounds.height * scale)
        configuration.showsCursor = false
        configuration.captureResolution = .nominal
        let target = try checkedTarget()
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: filter!, configuration: configuration)
        guard front?.processIdentifier == target.processIdentifier else {
            throw DesktopChange.lostFocus
        }
        let url = try await Task.detached(priority: .userInitiated) {
            guard
                let jpg = NSBitmapImageRep(cgImage: image).representation(
                    using: .jpeg, properties: [.compressionFactor: 0.76])
            else { throw Problem("Image unavailable.") }
            return "data:image/jpeg;base64," + jpg.base64EncodedString()
        }.value
        return Frame(
            image: url, width: image.width, height: image.height, application: target.localizedName ?? "Mac",
            pid: target.processIdentifier, display: display, bounds: bounds, pixels: image)
    }

    private func protectedApp(_ id: String) -> Bool {
        let blocked = [
            "terminal", "iterm", "warp-terminal", "ghostty", "scripteditor", "systempreferences",
            "password", "keychain", "securityagent", "authkit", "alacritty", "kitty", "wezterm",
        ]
        return blocked.contains(where: id.lowercased().contains) || id == Bundle.main.bundleIdentifier
    }

    private func checkedTarget() throws -> NSRunningApplication {
        guard let app = front, app.processIdentifier != getpid(), let id = app.bundleIdentifier else {
            throw Problem("Select an app to control first.")
        }
        guard !protectedApp(id), !IsSecureEventInputEnabled() else {
            throw Problem("Control paused in a protected context.")
        }
        return app
    }

    func validate(_ frame: Frame?) throws {
        guard AXIsProcessTrusted() else { throw Problem("Allow Accessibility access for meatproxy.") }
        let target = try checkedTarget()
        if let frame,
            frame.pid != target.processIdentifier || frame.display != CGMainDisplayID()
                || frame.bounds != CGDisplayBounds(frame.display)
        {
            throw DesktopChange.lostFocus
        }
    }

    func search(_ request: LocalSearch) async throws {
        try Task.checkCancellation()
        if let browser = request.browser,
            let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser)
        {
            _ = try await NSWorkspace.shared.open([request.url], withApplicationAt: app, configuration: .init())
        } else if !NSWorkspace.shared.open(request.url) {
            throw Problem("Browser unavailable.")
        }
    }

    func perform(_ action: Action, frame: Frame?, slow: Bool) async throws {
        try Task.checkCancellation()
        if action.op == .observe { return }
        if action.op == .wait {
            try await Task.sleep(for: .milliseconds(action.amount!))
            return
        }
        if action.op == .open {
            let name = action.value!
            if let site = Apps.sites[name.lowercased()], let url = URL(string: "https://" + site.host + "/") {
                guard NSWorkspace.shared.open(url) else { throw Problem("Browser unavailable.") }
                return
            }
            let resolved = Apps.names[name.lowercased()] ?? name
            let running = NSWorkspace.shared.runningApplications.first {
                $0.activationPolicy == .regular
                    && [$0.localizedName, $0.bundleURL?.deletingPathExtension().lastPathComponent]
                        .contains(where: { $0?.caseInsensitiveCompare(resolved) == .orderedSame })
            }
            let candidates = [
                "/System/Applications/", "/Applications/", NSHomeDirectory() + "/Applications/",
                "/System/Library/CoreServices/", "/System/Applications/Utilities/",
            ]
            .map { URL(fileURLWithPath: $0 + resolved + ".app") }
            guard
                let url = running?.bundleURL
                    ?? candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }),
                let id = Bundle(url: url)?.bundleIdentifier
            else { throw DesktopChange.unavailableApp }
            guard !protectedApp(id) else { throw Problem("Control paused in a protected app.") }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            return
        }
        if action.op == .mark, let frame {
            showMark(try frame.point(action.x, action.y), text: action.value ?? "")
            return
        }
        try await waitForTarget()
        try validate(frame)
        switch action.op {
        case .type:
            var chunk = [UniChar]()
            for ch in action.value! {
                let units = Array(ch.utf16)
                guard units.count <= 20 else { throw Problem("Character too long.") }
                if chunk.count + units.count > 20 {
                    try typeChunk(chunk)
                    try await Task.sleep(for: .milliseconds(7))
                    try validate(frame)
                    chunk.removeAll()
                }
                chunk += units
            }
            if !chunk.isEmpty { try typeChunk(chunk) }
        case .key:
            let (code, flags) = Action.keys[action.value!]!
            for down in [true, false] {
                let ev = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
                ev?.flags = flags
                try post(ev)
            }
        case .scroll:
            let ev = CGEvent(
                scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1,
                wheel1: Int32(action.amount!), wheel2: 0, wheel3: 0)
            if let frame {
                ev?.location = try frame.point(action.x, action.y)
            } else if let pointer = CGEvent(source: nil)?.location {
                ev?.location = pointer
            }
            try post(ev)
        default:
            guard let frame else { throw Problem("Screen capture required.") }
            let start = try frame.point(action.x, action.y)
            if slow, let here = CGEvent(source: nil)?.location {
                try await glide(here, start, drag: false, steps: 14)
                try validate(frame)
            }
            try mouse(.mouseMoved, start)
            if action.op == .move { return }
            if action.op == .drag {
                let end = try frame.point(action.endX, action.endY)
                try mouse(.leftMouseDown, start)
                do { try await glide(start, end, drag: true, steps: slow ? 26 : 9) } catch {
                    try? mouse(.leftMouseUp, CGEvent(source: nil)?.location ?? start)
                    throw error
                }
                try mouse(.leftMouseUp, end)
            } else {
                let right = action.op == .rightClick
                for n in 1...(action.op == .doubleClick ? 2 : 1) {
                    try mouse(right ? .rightMouseDown : .leftMouseDown, start, n)
                    try mouse(right ? .rightMouseUp : .leftMouseUp, start, n)
                }
            }
        }
    }

    private func glide(_ a: CGPoint, _ b: CGPoint, drag: Bool, steps: Int) async throws {
        for step in 1...steps {
            try await Task.sleep(for: .milliseconds(9))
            let t = CGFloat(step) / CGFloat(steps)
            try mouse(
                drag ? .leftMouseDragged : .mouseMoved,
                CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
        }
    }

    private func typeChunk(_ chars: [UniChar]) throws {
        for down in [true, false] {
            let ev = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
            ev?.keyboardSetUnicodeString(stringLength: chars.count, unicodeString: chars)
            try post(ev)
        }
    }

    private func mouse(_ type: CGEventType, _ point: CGPoint, _ count: Int = 1) throws {
        let ev = CGEvent(
            mouseEventSource: source, mouseType: type, mouseCursorPosition: point,
            mouseButton: type == .rightMouseDown || type == .rightMouseUp ? .right : .left)
        ev?.setIntegerValueField(.mouseEventClickState, value: Int64(count))
        try post(ev)
    }

    private func post(_ event: CGEvent?) throws {
        guard let event else { throw Problem("Input event unavailable.") }
        event.setIntegerValueField(.eventSourceUserData, value: Self.eventTag)
        event.post(tap: .cghidEventTap)
    }

    func clear() {
        markers.forEach { $0.orderOut(nil) }
        markers.removeAll()
        filter = nil
    }

    func showMark(_ point: CGPoint, text: String) {
        let screen = CGDisplayBounds(CGMainDisplayID())
        let w = NSPanel(
            contentRect: NSRect(origin: .zero, size: screen.size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        w.backgroundColor = .clear
        w.isOpaque = false
        w.ignoresMouseEvents = true
        w.level = .popUpMenu
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let labelX = max(120, min(screen.width - 120, point.x))
        let layer = ZStack {
            Circle().stroke(.white, lineWidth: 6).frame(width: 38, height: 38)
                .overlay(Circle().stroke(.blue, lineWidth: 3)).shadow(radius: 4).position(point)
            if !text.isEmpty {
                Text(String(text.prefix(50))).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                    .padding(.horizontal, 13).padding(.vertical, 8).foregroundStyle(.white)
                    .background(.blue, in: RoundedRectangle(cornerRadius: 15)).shadow(radius: 6)
                    .frame(maxWidth: 234).position(x: labelX, y: point.y < 85 ? point.y + 54 : point.y - 54)
            }
        }.frame(width: screen.width, height: screen.height)
        w.contentView = NSHostingView(rootView: layer)
        w.setFrame(NSRect(origin: .zero, size: screen.size), display: true)
        w.orderFrontRegardless()
        markers.append(w)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            w.orderOut(nil)
            self?.markers.removeAll { $0 === w }
        }
    }
}
