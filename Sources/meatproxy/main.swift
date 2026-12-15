import AppKit
import Carbon.HIToolbox
import SwiftUI

final class FloatingBar: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), let key = event.charactersIgnoringModifiers {
            let map = ["v": "paste:", "c": "copy:", "x": "cut:", "a": "selectAll:", "z": "undo:"]
            if let action = map[key] {
                return NSApp.sendAction(NSSelectorFromString(action), to: nil, from: self)
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let session = Session()
    private var settings: NSWindow!
    private var panel: FloatingBar!
    private var hotKey: EventHotKeyRef?
    private var shortcut = "⌃ Space"
    private var statusItem: NSStatusItem!
    private var monitors = [Any]()
    private var barSize = CGSize(width: 464, height: 65)

    func applicationDidFinishLaunching(_ notification: Notification) {
        registerShortcut()
        installMenu()
        panel = FloatingBar(
            contentRect: .init(origin: .zero, size: barSize),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let view = NSHostingView(
            rootView: Composer(
                s: session,
                resize: { [weak self] size in
                    DispatchQueue.main.async { self?.resize(size) }
                }))
        view.sizingOptions = []
        panel.contentView = view
        settings = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 635),
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        settings.title = "meatproxy"
        settings.titlebarAppearsTransparent = true
        settings.titleVisibility = .hidden
        settings.isMovableByWindowBackground = true
        settings.isReleasedWhenClosed = false
        settings.standardWindowButton(.miniaturizeButton)?.isHidden = true
        settings.standardWindowButton(.zoomButton)?.isHidden = true
        settings.contentView = NSHostingView(
            rootView: Setup(
                s: session, start: { [weak self] in self?.start() }, shortcut: shortcut,
                restart: { [weak self] in self?.restart() }
            )
            .ignoresSafeArea())
        settings.center()
        session.yieldFocus = { [weak self] in
            NotificationCenter.default.post(name: .blurComposer, object: nil)
            self?.panel.makeFirstResponder(nil)
            self?.panel.resignKey()
            self?.session.desktop.returnFocus()
        }
        session.hide = { [weak self] in self?.panel.orderOut(nil) }
        session.passThrough = { [weak self] in self?.panel.ignoresMouseEvents = $0 }
        session.openSettings = { [weak self] in self?.configure() }
        installMonitors()
        session.connect()
        if session.screen && session.accessibility && UserDefaults.standard.bool(forKey: "welcomed") {
            start()
        } else {
            configure()
        }
    }

    private func restart() {
        session.end()
        if let hotKey {
            UnregisterEventHotKey(hotKey)
            self.hotKey = nil
        }
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) {
            [weak self] app, error in
            DispatchQueue.main.async {
                if app != nil {
                    NSApp.terminate(nil)
                } else {
                    self?.registerShortcut()
                    self?.session.authError = error?.localizedDescription ?? "Reopen meatproxy from Finder."
                }
            }
        }
    }

    private func installMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let menu = NSMenu()
        menu.addItem(withTitle: "Open meatproxy", action: #selector(reveal), keyEquivalent: "")
        menu.addItem(withTitle: "Preferences & Permissions…", action: #selector(configure), keyEquivalent: ",")
        menu.addItem(withTitle: "End session", action: #selector(endSession), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(
            withTitle: "Quit meatproxy", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = menu
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        for (name, selector, key) in [
            ("Undo", "undo:", "z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"),
            ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a"),
        ] {
            edit.addItem(withTitle: name, action: NSSelectorFromString(selector), keyEquivalent: key)
        }
        main.addItem(editItem)
        editItem.submenu = edit
        NSApp.mainMenu = main
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "paperplane.fill", accessibilityDescription: "meatproxy")
        statusItem.button?.toolTip = "meatproxy · " + shortcut
        statusItem.menu = menu.copy() as? NSMenu
    }

    private func registerShortcut() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, opaque in
                guard let opaque else { return OSStatus(eventNotHandledErr) }
                let app = Unmanaged<AppDelegate>.fromOpaque(opaque).takeUnretainedValue()
                DispatchQueue.main.async { app.reveal() }
                return noErr
            }, 1, &spec, pointer, nil)
        let id = EventHotKeyID(signature: 0x564f_4c4f, id: 1)
        if RegisterEventHotKey(
            UInt32(kVK_Space), UInt32(controlKey), id, GetApplicationEventTarget(), 0, &hotKey) != noErr
        {
            shortcut = "⌃ ⌥ Space"
            if RegisterEventHotKey(
                UInt32(kVK_Space), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &hotKey)
                != noErr
            {
                shortcut = "Menu bar"
            }
        }
    }

    private func installMonitors() {
        if let m = NSEvent.addGlobalMonitorForEvents(
            matching: [.keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel, .leftMouseDragged],
            handler: { [weak self] event in
                self?.session.inputEvent(event)
            })
        {
            monitors.append(m)
        }
        if let m = NSEvent.addLocalMonitorForEvents(
            matching: .keyDown,
            handler: { [weak self] e in
                if e.keyCode == 53 && self?.panel.isVisible == true {
                    self?.session.keyEscape()
                    return nil
                }
                return e
            })
        {
            monitors.append(m)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(reposition), name: NSApplication.didChangeScreenParametersNotification,
            object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(endSession), name: NSWorkspace.screensDidSleepNotification, object: nil)
    }

    private func resize(_ size: CGSize) {
        guard size.width > 0, size.height > 0, let display = NSScreen.screens.first else { return }
        barSize = size
        let rect = NSRect(
            x: display.visibleFrame.midX - size.width / 2, y: display.visibleFrame.minY + 26, width: size.width,
            height: size.height)
        panel.setFrame(rect.integral, display: true)
        panel.invalidateShadow()
    }

    @objc func reposition() { resize(barSize) }
    @objc func endSession() { session.end() }

    @objc func configure() {
        if session.busy { session.stop() }
        if session.listening { session.toggleVoice() }
        panel.orderOut(nil)
        session.refresh()
        NSApp.activate()
        settings.makeKeyAndOrderFront(nil)
    }

    @objc func reveal() {
        if !session.connected {
            configure()
            return
        }
        start()
    }

    func start() {
        UserDefaults.standard.set(true, forKey: "welcomed")
        settings.orderOut(nil)
        session.desktop.returnFocus()
        session.compact = false
        session.prepareSession()
        reposition()
        panel.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { NotificationCenter.default.post(name: .focusComposer, object: nil) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        reveal()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        session.end()
        session.codex.close()
        if let hotKey { UnregisterEventHotKey(hotKey) }
        monitors.forEach(NSEvent.removeMonitor)
    }
}

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--voice-worker" {
    MainActor.assumeIsolated { VoiceWorker.run(locale: CommandLine.arguments[2]) }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
