import SwiftUI

struct Logo: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 0.23).fill(
                LinearGradient(
                    colors: [
                        Color(red: 0.25, green: 0.83, blue: 1), .blue,
                        Color(red: 0.22, green: 0.14, blue: 0.78),
                    ],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
            Path { p in
                p.move(to: CGPoint(x: 0.14, y: 0.56))
                p.addQuadCurve(to: CGPoint(x: 0.84, y: 0.20), control: CGPoint(x: 0.40, y: 0.26))
                p.addQuadCurve(to: CGPoint(x: 0.49, y: 0.85), control: CGPoint(x: 0.79, y: 0.63))
                p.addQuadCurve(to: CGPoint(x: 0.43, y: 0.62), control: CGPoint(x: 0.43, y: 0.73))
                p.addLine(to: CGPoint(x: 0.68, y: 0.36))
                p.addLine(to: CGPoint(x: 0.37, y: 0.56))
                p.addQuadCurve(to: CGPoint(x: 0.14, y: 0.56), control: CGPoint(x: 0.28, y: 0.59))
            }.fill(.white)
        }.frame(width: 1, height: 1)
    }
}

struct AppMark: View {
    let side: CGFloat
    var body: some View { Logo().scaleEffect(side).frame(width: side, height: side) }
}

struct AccessRow: View {
    let symbol: String
    let name: String
    let purpose: String
    let enabled: Bool
    var button = "Allow"
    let action: () -> Void
    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: symbol).font(.system(size: 19, weight: .medium))
                .foregroundStyle(.secondary).frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.system(size: 14, weight: .medium))
                Text(purpose).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            if enabled {
                Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
                    .accessibilityLabel("Enabled")
            } else {
                Button(button, action: action).controlSize(.regular)
            }
        }.frame(minHeight: 46)
    }
}

struct Setup: View {
    @ObservedObject var s: Session
    @State private var advanced = false
    let start: () -> Void
    let shortcut: String
    let restart: () -> Void
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button {
                    advanced.toggle()
                } label: {
                    Image(systemName: advanced ? "chevron.left" : "slider.horizontal.3")
                        .font(.system(size: 15, weight: .medium)).frame(width: 29, height: 29)
                }.buttonStyle(.glass).buttonBorderShape(.circle).help(advanced ? "Back" : "Preferences")
                Text(shortcut).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 5).background(
                        .quaternary.opacity(0.55), in: Capsule())
            }
            AppMark(side: 64).shadow(color: .blue.opacity(0.22), radius: 12, y: 6)
            Text(advanced ? "Preferences" : "meatproxy").font(.system(size: 33, weight: .bold, design: .rounded))
                .padding(.top, 13)
            Text(advanced ? s.model : "Control your Mac with voice or text.")
                .foregroundStyle(.secondary).font(.system(size: 15)).padding(.top, 4)
            if advanced { preferences } else { access }
            Spacer(minLength: 12)
            if !s.authError.isEmpty {
                Text(s.authError).foregroundStyle(.red).lineLimit(3).padding(.bottom, 8)
            }
            Button {
                if advanced { advanced = false } else if !s.connected { s.connect(login: true) } else { start() }
            } label: {
                HStack(spacing: 8) {
                    if s.connecting { ProgressView().controlSize(.small) }
                    Text(
                        advanced
                            ? "Done"
                            : s.connecting ? "Connecting…" : !s.connected ? "Sign in with ChatGPT" : "Open meatproxy")
                    if !s.connecting && !advanced { Image(systemName: "arrow.right") }
                }.font(.system(size: 15, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 31)
            }.buttonStyle(.glassProminent).controlSize(.large).disabled(s.connecting)
            Text("Independent app · Sign-in via Codex").font(.caption).foregroundStyle(.secondary).padding(
                .top, 13)
        }.padding(.horizontal, 30).padding(.top, 23).padding(.bottom, 20)
            .frame(width: 480, height: 635)
            .background(
                LinearGradient(colors: [Color.blue.opacity(0.09), .clear], startPoint: .top, endPoint: .center)
            )
            .onReceive(Timer.publish(every: 0.8, on: .main, in: .common).autoconnect()) { _ in
                if NSApp.windows.contains(where: { $0.isVisible && $0.title == "meatproxy" }) { s.refresh() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) {
                _ in s.refresh()
            }
    }

    private var access: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 8) {
                AccessRow(
                    symbol: "person.crop.circle", name: "ChatGPT",
                    purpose: s.connected ? "Codex connected" : "Use your ChatGPT account",
                    enabled: s.connected, button: "Sign in"
                ) { s.connect(login: true) }
                Divider()
                AccessRow(
                    symbol: "macwindow", name: "Screen Recording", purpose: "See the main display",
                    enabled: s.screen
                ) { s.authorize(true) }
                Divider()
                AccessRow(
                    symbol: "cursorarrow.motionlines", name: "Accessibility",
                    purpose: "Click and type in apps", enabled: s.accessibility
                ) { s.authorize(false) }
            }.padding(.horizontal, 17).padding(.vertical, 12)
                .background(.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 21))
                .overlay(RoundedRectangle(cornerRadius: 21).stroke(.quaternary, lineWidth: 0.6))
            if !s.screen || !s.accessibility {
                HStack(spacing: 12) {
                    Text(
                        "Already enabled? Restart meatproxy. If a checkmark is still missing, remove the old entry in System Settings and add this copy."
                    )
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(
                        horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    VStack {
                        Button("Restart meatproxy", action: restart)
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                        }.buttonStyle(.link)
                    }.controlSize(.small)
                }
            } else {
                Label("Screen recording and control enabled", systemImage: "checkmark.shield")
                    .foregroundStyle(.green)
            }
            Text(
                "meatproxy runs commands automatically. "
                    + "Visual tasks send your request and screenshots to Codex. Press Esc twice to end the session."
            )
            .font(.system(size: 12)).foregroundStyle(.secondary).lineSpacing(2).fixedSize(
                horizontal: false, vertical: true)
        }.padding(.top, 24)
    }

    private var preferences: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Model speed", selection: $s.tier) {
                ForEach(s.fastOptions, id: \.self) { t in
                    Text(t == "priority" ? "Fast" : t == "ultrafast" ? "Ultrafast" : "Standard").tag(t)
                }
            }.pickerStyle(.segmented)
            Text("Fast and Ultrafast may use more of your quota or credits.").font(.caption).foregroundStyle(
                .secondary)
            Picker("Dictation", selection: $s.voiceLocale) {
                Text("English (US)").tag("en-US")
                Text("Italian").tag("it-IT")
            }.disabled(s.listening)
            Toggle("Slow down the pointer", isOn: $s.slow)
            Label("Automatic execution", systemImage: "bolt.fill").foregroundStyle(.secondary)
            Text(
                "meatproxy can click or type in the wrong place. Move the mouse to interrupt it."
            )
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Custom instructions").fontWeight(.medium)
            TextField("Example — Show me where to click", text: $s.rules, axis: .vertical).lineLimit(2...3)
                .textFieldStyle(.roundedBorder)
        }.toggleStyle(.switch).padding(.top, 22)
    }
}

// Use AppKit target/action for Send to avoid SwiftUI's crashing _ButtonGesture path.
struct SendButton: NSViewRepresentable {
    let action: @MainActor () -> Void

    final class Control: NSButton {
        var submit: (@MainActor () -> Void)?

        @objc func sendDraft() { submit?() }
    }

    func makeNSView(context: Context) -> Control {
        let button = Control()
        button.title = ""
        button.isBordered = false
        button.setButtonType(.momentaryChange)
        button.target = button
        button.action = #selector(Control.sendDraft)
        button.toolTip = "Send"
        button.setAccessibilityLabel("Send")
        return button
    }

    func updateNSView(_ button: Control, context: Context) {
        button.submit = action
    }

    static func dismantleNSView(_ button: Control, coordinator: ()) {
        button.submit = nil
    }
}

struct Composer: View {
    @ObservedObject var s: Session
    let resize: (CGSize) -> Void
    @FocusState private var focused: Bool
    private var active: Bool { s.busy || s.listening }
    private var empty: Bool { s.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(spacing: 8) {
            if !s.compact && (!s.message.isEmpty || s.busy || !s.partial.isEmpty) {
                feedback
            }
            HStack(spacing: 8) {
                if s.compact {
                    circle("chevron.up", "Expand") { s.compact = false }
                } else {
                    Menu {
                        Button("Minimize") { s.compact = true }
                        Button("Preferences & Permissions…") { s.openSettings() }
                        Button("End session") { s.end() }
                        Divider()
                        Button("Quit meatproxy") { NSApp.terminate(nil) }
                    } label: {
                        Image(systemName: "chevron.down").fontWeight(.semibold).frame(width: 23, height: 34)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    TextField(s.listening ? "Speak or type" : "Control your Mac", text: $s.draft)
                        .font(.system(size: 19)).textFieldStyle(.plain).focused($focused)
                        .onSubmit(submitDraft)
                }
                if !empty && !s.compact {
                    SendButton(action: submitDraft)
                        .frame(width: 38, height: 38)
                        .background {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 38, height: 38)
                                .background(.blue, in: Circle())
                                .accessibilityHidden(true)
                        }
                } else {
                    Button {
                        focused = false
                        s.toggleVoice()
                    } label: {
                        Group {
                            if s.listening {
                                Image(systemName: "waveform").symbolEffect(
                                    .variableColor.iterative, options: .repeating)
                            } else {
                                Image(systemName: "mic.fill")
                            }
                        }.font(.system(size: 18, weight: .medium)).frame(width: 38, height: 38)
                            .foregroundStyle(s.listening ? Color.white : .primary)
                            .background(s.listening ? Color.blue : .primary.opacity(0.09), in: Circle())
                    }.buttonStyle(.plain).help(s.listening ? "Turn off microphone" : "Start listening")
                }
                if s.busy { circle("stop.fill", "Stop") { s.stop() } }
            }.padding(.leading, s.compact ? 8 : 13).padding(.trailing, 10)
                .frame(width: s.compact ? (s.busy ? 148 : 104) : 458, height: 59)
                .glassEffect(.regular.tint(active ? .blue.opacity(0.18) : .clear), in: .capsule)
        }.padding(3).fixedSize()
            .onGeometryChange(for: CGSize.self) {
                $0.size
            } action: {
                resize($0)
            }
            .onReceive(NotificationCenter.default.publisher(for: .focusComposer)) { _ in focused = true }
            .onReceive(NotificationCenter.default.publisher(for: .blurComposer)) { _ in focused = false }
    }

    private func submitDraft() {
        focused = false
        s.sendDraft()
    }

    private func circle(_ icon: String, _ title: String, _ action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold)).frame(width: 38, height: 38)
                .foregroundStyle(Color.primary)
                .background(Color.primary.opacity(0.09), in: Circle())
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
    }

    private var feedback: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if s.busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "paperplane.fill").foregroundStyle(
                        .blue)
                }
                Text(
                    !s.partial.isEmpty
                        ? (s.speechStatus.isEmpty ? "Listening" : s.speechStatus + " · Listening")
                        : s.busy ? s.status : "meatproxy"
                )
                .lineLimit(1).font(.system(size: 13, weight: .semibold))
                Spacer()
                if !s.elapsed.isEmpty {
                    Text(s.elapsed).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .help("Time to first action or reply")
                }
                if !s.busy {
                    Button {
                        s.message = ""
                        s.desktop.clear()
                    } label: {
                        Image(systemName: "xmark")
                    }.buttonStyle(.plain)
                }
            }
            if !s.partial.isEmpty || !s.message.isEmpty {
                Text(s.partial.isEmpty ? s.message : s.partial)
                    .font(.system(size: 14)).lineSpacing(2).lineLimit(9).textSelection(.enabled).fixedSize(
                        horizontal: false, vertical: true)
            }
        }.padding(17).frame(width: 448, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: 23))
    }
}

extension Notification.Name {
    static let focusComposer = Self("meatproxy.focus")
    static let blurComposer = Self("meatproxy.blur")
}
