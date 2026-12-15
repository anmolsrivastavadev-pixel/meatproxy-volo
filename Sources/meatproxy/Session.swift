import AppKit
import SwiftUI

@MainActor final class Session: ObservableObject {
    let codex = Codex()
    let desktop: Desktop
    let voice = Voice()
    @Published var connected = false
    @Published var connecting = false
    @Published var authError = ""
    @Published var screen = false
    @Published var accessibility = false
    @Published var busy = false
    @Published var listening = false
    @Published var compact = false
    @Published var draft = ""
    @Published var partial = ""
    @Published var message = ""
    @Published var status = ""
    @Published var elapsed = ""
    @Published var fastOptions = ["default"]
    @Published var model = ""
    @Published var tier = UserDefaults.standard.string(forKey: "tier") ?? "default" {
        didSet { UserDefaults.standard.set(tier, forKey: "tier") }
    }
    @Published var voiceLocale = UserDefaults.standard.string(forKey: "voiceLocale") ?? "en-US" {
        didSet { UserDefaults.standard.set(voiceLocale, forKey: "voiceLocale") }
    }
    @Published var slow = UserDefaults.standard.bool(forKey: "slow") {
        didSet { UserDefaults.standard.set(slow, forKey: "slow") }
    }
    @Published var rules = UserDefaults.standard.string(forKey: "rules") ?? "" {
        didSet { UserDefaults.standard.set(rules, forKey: "rules") }
    }
    var yieldFocus: () -> Void = {}
    var passThrough: (Bool) -> Void = { _ in }
    var hide: () -> Void = {}
    var openSettings: () -> Void = {}
    private var thread: String?
    private var prewarm: Task<String, Error>?
    private var turn: String?
    private var operation: Task<Void, Never>?
    private var executing: Task<ScreenResult, Error>?
    private var frame: Frame?
    private var epoch = 0
    private var lastRequest = ""
    private var loop: ComputerLoop?
    private var started = Date()
    private var timeout: Task<Void, Never>?
    private var lastEscape = Date.distantPast
    private var preparedRules = ""
    private var partialAnswer = ""
    private var spokenLead: SpokenCommand.Lead?
    private var pendingWords = ""
    private var pendingBrowser: String?
    private var pendingUntil = Date.distantPast
    private var pendingPlan: String?
    private var speechEndpoint: CheckedContinuation<Bool, Never>?
    private var attemptedPlan = false
    private var stagedAnswer: String?
    @Published var speechStatus = ""

    init(desktop: Desktop? = nil) {
        self.desktop = desktop ?? Desktop()
        refresh()
        codex.event = { [weak self] in self?.receive($0, $1) }
        codex.disconnected = { [weak self] in
            self?.cancel()
            self?.connected = false
            self?.authError = "Connection lost. Try again."
            self?.openSettings()
        }
        codex.tool = { [weak self] params in
            guard let self else { throw CancellationError() }
            return try await self.toolCall(params)
        }
        voice.partial = { [weak self] in self?.hear($0) }
        voice.lead = { [weak self] in self?.beginLead($0) }
        voice.prepare = { [weak self] in self?.planSpeech($0) }
        voice.dispatch = { [weak self] in self?.finishSpeech($0) }
        voice.failed = { [weak self] in
            self?.resetSpeech()
            self?.listening = false
            self?.compact = false
            self?.message = $0
        }
    }

    func refresh() {
        let currentScreen = CGPreflightScreenCaptureAccess()
        let currentAccessibility = AXIsProcessTrusted()
        if screen != currentScreen { screen = currentScreen }
        if accessibility != currentAccessibility { accessibility = currentAccessibility }
    }

    func authorize(_ display: Bool) {
        refresh()
        if display && !screen {
            if !CGRequestScreenCaptureAccess() { settingsURL("ScreenCapture") }
        } else if !display && !accessibility {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            if !AXIsProcessTrustedWithOptions(options) { settingsURL("Accessibility") }
        }
        refresh()
    }

    private func settingsURL(_ id: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + id) {
            NSWorkspace.shared.open(url)
        }
    }

    func connect(login: Bool = false) {
        guard !connecting else { return }
        connecting = true
        authError = ""
        Task {
            defer { connecting = false }
            do {
                try await codex.start()
                guard try await codex.authenticated() else {
                    connected = false
                    if login { try await codex.login() }
                    return
                }
                let models = try await codex.models()
                guard
                    let choice = models.first(where: { $0["model"] as? String == "gpt-6.2-sol" })
                        ?? models.first,
                    let name = choice["model"] as? String
                else { throw Problem("No model with image support is available.") }
                model = name
                fastOptions =
                    ["default"]
                    + (choice["serviceTiers"] as? [JSON] ?? []).compactMap { $0["id"] as? String }
                    .filter { $0 == "priority" || $0 == "ultrafast" }
                if !fastOptions.contains(tier) { tier = "default" }
                connected = true
                prepareSession()
            } catch {
                connected = false
                authError = error.localizedDescription
            }
        }
    }

    func prepareSession() {
        if preparedRules != rules { discardSession() }
        guard connected, thread == nil, prewarm == nil else { return }
        preparedRules = rules
        let config = rules
        prewarm = Task { [codex, model] in
            let id = try await codex.session(model: model, rules: config)
            if Task.isCancelled {
                _ = try? await codex.request("thread/unsubscribe", ["threadId": id])
                throw CancellationError()
            }
            return id
        }
    }

    private func discardSession() {
        if let thread {
            if let turn { codex.interrupt(thread, turn) }
            Task { _ = try? await codex.request("thread/unsubscribe", ["threadId": thread]) }
        } else if let task = prewarm {
            task.cancel()
            Task {
                if let id = try? await task.value {
                    _ = try? await codex.request("thread/unsubscribe", ["threadId": id])
                }
            }
        }
        prewarm = nil
        thread = nil
        turn = nil
    }

    private func resetSpeech() {
        if pendingPlan != nil { cancel() }
        spokenLead = nil
        speechStatus = ""
        pendingWords = ""
        pendingBrowser = nil
        attemptedPlan = false
    }

    private func hear(_ value: String) {
        partial = value
        guard !value.isEmpty else { return }
        if pendingUntil < Date() {
            pendingWords = ""
            pendingBrowser = nil
        } else if !pendingWords.isEmpty {
            pendingUntil = Date().addingTimeInterval(6)
        }
        let phrase = SpokenCommand(value)
        if phrase.isStop {
            stop()
            return
        }
        if let plan = pendingPlan, phrase.normalized != plan {
            cancel()
            speechStatus = ""
        }
    }

    private func beginLead(_ lead: SpokenCommand.Lead) {
        guard connected, spokenLead == nil, pendingWords.isEmpty,
            SpokenCommand(partial).early == lead
        else { return }
        let first = SpokenCommand(partial).words.prefix(lead.count).joined(separator: " ")
        spokenLead = lead
        speechStatus = lead.action.description
        submit(first)
    }

    // Only begin a visual inference on a stable, actionable hypothesis. Never
    // post its mouse or keyboard events until the endpoint confirms the text.
    private func planSpeech(_ text: String) {
        let phrase = SpokenCommand(text)
        guard connected, !busy, !attemptedPlan, pendingWords.isEmpty,
            !phrase.incomplete, !phrase.isStop, phrase.words.count >= 4,
            phrase.early == nil || spokenLead != nil
        else { return }
        let tail = phrase.remaining(after: spokenLead)
        let request = SpokenCommand(tail)
        let visual = [
            "show", "find", "select", "move", "arrange", "sort", "resize", "draw", "format", "where", "what",
            "how", "which",
            "mostra", "mostrami", "trova", "seleziona", "sposta", "sistema", "ordina", "ridimensiona", "disegna",
            "formatta", "indica", "dov’è", "dove", "come", "qual", "quale", "quanto", "cosa",
        ]
        guard let verb = request.words.first, visual.contains(verb),
            Action.shortcut(tail) == nil, LabelRequest(tail) == nil,
            request.corrected == tail
        else { return }
        attemptedPlan = true
        speechStatus = "Checking the screen"
        submit(tail, provisional: phrase.normalized)
    }

    private func finishSpeech(_ raw: String) {
        let fragment = SpokenCommand(raw)
        guard !fragment.isStop else {
            stop()
            return
        }
        let combined = pendingUntil > Date() && !pendingWords.isEmpty ? pendingWords + " " + raw : raw
        let full = SpokenCommand(combined)
        if let plan = pendingPlan, plan == full.normalized {
            pendingPlan = nil
            let gate = speechEndpoint
            speechEndpoint = nil
            gate?.resume(returning: true)
            if let result = stagedAnswer {
                finish(result)
                stagedAnswer = nil
            }
            resetSpeech()
            return
        }
        if pendingPlan != nil { cancel() }
        let lead = spokenLead
        let opened = lead?.action.op == .open ? lead?.action.value : pendingBrowser
        let rest = full.remaining(after: lead)
        let tail = SpokenCommand(rest)
        if !rest.isEmpty && tail.incomplete {
            resetSpeech()
            pendingWords = rest
            pendingBrowser = opened
            pendingUntil = Date().addingTimeInterval(6)
            message = "Still listening…"
            let until = pendingUntil
            Task {
                try? await Task.sleep(for: .seconds(6))
                if pendingUntil == until && !pendingWords.isEmpty && partial.isEmpty {
                    pendingWords = ""
                    pendingBrowser = nil
                    message = "Incomplete sentence. Please repeat the command."
                }
            }
            return
        }
        let corrected = SpokenCommand(tail.corrected)
        let text = Action.shortcut(corrected.normalized) == nil ? corrected.text : corrected.normalized
        resetSpeech()
        guard !text.isEmpty else { return }
        let id = epoch
        let previous = lead != nil ? operation : nil
        let next = { [weak self] in
            guard let self, self.epoch == id else { return }
            self.submit(text, opened: opened)
        }
        if let previous {
            Task {
                await previous.value
                next()
            }
        } else {
            next()
        }
    }

    private func awaitEndpoint(_ id: Int) async throws {
        if pendingPlan != nil {
            guard speechEndpoint == nil else { throw CancellationError() }
            let committed = await withCheckedContinuation { speechEndpoint = $0 }
            guard committed else { throw CancellationError() }
        }
        try check(id)
    }

    func toggleVoice() {
        if listening {
            listening = false
            resetSpeech()
            voice.stop()
            compact = false
            return
        }
        voice.localeID = voiceLocale
        listening = true
        message = ""
        Task {
            guard listening else { return }
            do { try await voice.start() } catch is CancellationError {} catch {
                listening = false
                message = error.localizedDescription
            }
        }
    }

    func sendDraft() {
        resetSpeech()
        voice.discardPhrase()
        let prompt = draft
        draft = ""
        submit(prompt)
    }

    func submit(_ input: String, opened: String? = nil, provisional: String? = nil) {
        let prompt = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        if SpokenCommand(prompt).isStop {
            stop()
            return
        }
        guard connected else {
            openSettings()
            return
        }
        let correction = busy ? lastRequest : ""
        cancel()
        let id = epoch
        pendingPlan = provisional
        lastRequest = prompt
        status = prompt
        elapsed = ""
        message = ""
        partialAnswer = ""
        busy = true
        let loop = ComputerLoop(desktop)
        self.loop = loop
        started = Date()
        yieldFocus()
        armTimeout()
        operation = Task {
            do {
                try check(id)
                if let search = LocalSearch(prompt, opened: opened) {
                    try check(id)
                    try await desktop.search(search)
                    try check(id)
                    recordLatency()
                    finish("Google search · " + search.query)
                    return
                }
                if let quick = Action.shortcut(prompt) {
                    try check(id)
                    do {
                        try await desktop.perform(quick, frame: nil, slow: slow)
                        try check(id)
                        recordLatency()
                        finish(quick.description)
                        return
                    } catch DesktopChange.unavailableApp {
                        // Let the visual operator choose an available alternative.
                    }
                }
                prepareSession()
                let shot = try await loop.observe()
                try check(id)
                if let local = LabelRequest(prompt), let pixels = shot.pixels,
                    let action = try await local.find(in: pixels)
                {
                    try check(id)
                    recordLatency()
                    try check(id)
                    if !action.annotationOnly { passThrough(true) }
                    try await desktop.perform(action, frame: shot, slow: slow)
                    try check(id)
                    passThrough(false)
                    finish(action.op == .mark ? "Highlighted “\(local.label)”." : action.description)
                    return
                }
                try check(id)
                if thread == nil, let warm = prewarm {
                    let session = try await warm.value
                    try check(id)
                    thread = session
                    prewarm = nil
                }
                guard let thread else { throw Problem("Session not ready. Try again.") }
                frame = shot
                let context = opened.map { "Already opened \($0). Continue from the visible app. " } ?? ""
                let text =
                    context
                    + (correction.isEmpty
                        ? prompt : "Interrupted task: \(correction)\nNew instruction: \(prompt)")
                let taskID = try await codex.run(thread: thread, text: text, frame: shot, tier: tier)
                if epoch == id && busy { turn = taskID } else { codex.interrupt(thread, taskID) }
            } catch {
                if epoch == id { stop(error.localizedDescription) }
            }
        }
    }

    private func armTimeout() {
        timeout?.cancel()
        timeout = Task {
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            stop("Request timed out. Try again.")
        }
    }

    private func check(_ id: Int) throws {
        try Task.checkCancellation()
        if id != epoch || !busy { throw CancellationError() }
    }

    private func recordLatency() {
        if elapsed.isEmpty {
            let seconds = Date().timeIntervalSince(started)
            elapsed = seconds < 1 ? "\(Int(seconds*1000)) ms" : String(format: "%.2f s", seconds)
        }
    }

    private func toolCall(_ params: JSON) async throws -> ScreenResult {
        guard busy, let thread, thread == params["threadId"] as? String,
            let turn, turn == params["turnId"] as? String,
            let args = params["arguments"] as? JSON,
            let shot = frame, let loop, executing == nil
        else { throw CancellationError() }
        let id = epoch
        try await awaitEndpoint(id)
        let actions = try Action.parse(args, frame: shot)
        recordLatency()
        armTimeout()
        yieldFocus()
        let job = Task {
            try check(id)
            return try await loop.run(
                actions, from: shot, slow: slow,
                progress: { text in
                    if self.epoch == id { self.status = text }
                },
                passThrough: { enabled in
                    if self.epoch == id { self.passThrough(enabled) }
                })
        }
        executing = job
        defer {
            if epoch == id {
                executing = nil
                passThrough(false)
            }
        }
        do {
            let outcome = try await job.value
            try check(id)
            if actions.allSatisfy({ $0.op == .mark }) {
                let labels = actions.compactMap(\.value).filter { !$0.isEmpty }.joined(separator: " · ")
                finish(labels.isEmpty ? "Highlighted" : labels)
                codex.interrupt(thread, turn)
            } else {
                frame = outcome.frame
            }
            return outcome
        } catch {
            if epoch == id { stop(error.localizedDescription) }
            throw error
        }
    }

    private func receive(_ name: String, _ p: JSON) {
        if name == "account/login/completed" {
            if p["success"] as? Bool == true { connect() } else { authError = "Sign-in interrupted. Try again." }
            return
        }
        if name == "account/updated", p["authMode"] as? String != "chatgpt" {
            connected = false
            stop()
            openSettings()
            return
        }
        guard busy, let thread, p["threadId"] as? String == thread else { return }
        if name == "item/agentMessage/delta", p["turnId"] as? String == turn {
            partialAnswer += p["delta"] as? String ?? ""
            if pendingPlan == nil { message = partialAnswer }
        }
        if name == "turn/completed", let t = p["turn"] as? JSON,
            let turn, t["id"] as? String == turn
        {
            if let error = t["error"] as? JSON {
                stop(error["message"] as? String ?? "Action failed.")
            } else {
                let items = t["items"] as? [JSON] ?? []
                let answer = items.last(where: { $0["type"] as? String == "agentMessage" })?["text"] as? String
                recordLatency()
                finish(answer ?? (partialAnswer.isEmpty ? "Done" : partialAnswer))
            }
        }
    }

    private func finish(_ result: String) {
        if pendingPlan != nil {
            stagedAnswer = result
            return
        }
        busy = false
        turn = nil
        frame = nil
        loop = nil
        message = result
        timeout?.cancel()
        operation = nil
    }

    private func cancel() {
        epoch += 1
        speechEndpoint?.resume(returning: false)
        speechEndpoint = nil
        pendingPlan = nil
        stagedAnswer = nil
        operation?.cancel()
        executing?.cancel()
        executing = nil
        timeout?.cancel()
        passThrough(false)
        if busy { discardSession() }
        busy = false
        frame = nil
        loop = nil
    }

    func stop(_ text: String = "Stopped") {
        cancel()
        resetSpeech()
        voice.discardPhrase()
        desktop.clear()
        message = text
        elapsed = ""
    }

    func end() {
        stop("")
        discardSession()
        listening = false
        voice.stop()
        compact = false
        draft = ""
        lastRequest = ""
        hide()
    }

    func keyEscape() {
        let now = Date()
        if now.timeIntervalSince(lastEscape) < 1 {
            end()
        } else if busy || !partial.isEmpty {
            stop()
        } else {
            message = ""
            desktop.clear()
        }
        lastEscape = now
    }

    func inputEvent(_ event: NSEvent) {
        guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != Desktop.eventTag else { return }
        if event.type == .keyDown && event.keyCode == 53 {
            keyEscape()
            return
        }
        guard busy || spokenLead != nil else { return }
        if event.type == .mouseMoved && abs(event.deltaX) + abs(event.deltaY) < 2 { return }
        stop("You took control.")
    }
}
