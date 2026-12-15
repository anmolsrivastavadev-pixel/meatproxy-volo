import AVFoundation
import Accelerate
import Speech

/// Feeds exactly the same stream for the microphone and the audio replay test.
final class SpeechInput: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let stream: AsyncStream<AnalyzerInput>.Continuation
    private let meter: @Sendable (Double, Float) -> Void

    init(
        from source: AVAudioFormat, to target: AVAudioFormat,
        stream: AsyncStream<AnalyzerInput>.Continuation,
        meter: @escaping @Sendable (Double, Float) -> Void
    ) throws {
        guard let converter = AVAudioConverter(from: source, to: target) else {
            throw Problem("Unsupported microphone format.")
        }
        self.converter = converter
        self.stream = stream
        self.meter = meter
    }

    // Called serially by the capture queue. Each yielded buffer has its own storage.
    func append(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0, buffer.format == converter.inputFormat else { return }
        let duration = Double(buffer.frameLength) / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(ceil(duration * converter.outputFormat.sampleRate)) + 16
        guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else {
            return
        }
        var sent = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, flag in
            if sent {
                flag.pointee = .noDataNow
                return nil
            }
            sent = true
            flag.pointee = .haveData
            return buffer
        }
        guard status != .error, output.frameLength > 0 else { return }
        var rms: Float = 0
        if let samples = buffer.floatChannelData?.pointee {
            vDSP_rmsqv(samples, vDSP_Stride(buffer.stride), &rms, vDSP_Length(buffer.frameLength))
        }
        stream.yield(AnalyzerInput(buffer: output))
        meter(Double(output.frameLength) / output.format.sampleRate, 20 * log10(max(0.00001, rms)))
    }
    func finish() { stream.finish() }
}

@MainActor final class Voice {
    var localeID = "en-US"
    var microphone: Microphone?
    private var worker: Process?
    private var control: Pipe?
    private var latest = ""
    private var startup: Task<Void, Never>?
    private var analyzer: SpeechAnalyzer?
    private var source: SpeechInput?
    private var results: Task<Void, Never>?
    private var generation = 0
    private var clock = UtteranceClock()
    private var finalized = ""
    private var boundary = 0.0
    private var finishing = false
    private var proposed = false
    private var preparing = false
    private var suppressed = false
    var partial: (String) -> Void = { _ in }
    var lead: (SpokenCommand.Lead) -> Void = { _ in }
    var prepare: (String) -> Void = { _ in }
    var dispatch: (String) -> Void = { _ in }
    var failed: (String) -> Void = { _ in }

    func start() async throws {
        stop()
        let current = generation
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        guard generation == current else { throw CancellationError() }
        guard granted else { throw Problem("Enable microphone access for meatproxy in Privacy & Security.") }
        guard let executable = Bundle.main.executableURL else { throw Problem("Cannot start voice input.") }
        try launchWorker(executable, arguments: ["--voice-worker", localeID])
    }

    func launchWorker(_ executable: URL, arguments: [String]) throws {
        let proc = Process()
        let input = Pipe()
        let output = Pipe()
        proc.executableURL = executable
        proc.arguments = arguments
        proc.standardInput = input
        proc.standardOutput = output
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        control = input
        worker = proc
        startup = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard let self, self.worker === proc else { return }
            self.stop()
            self.failed("Voice input timed out. Check your microphone and dictation language.")
        }
        let stream = output.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var data = Data()
            let decoder = JSONDecoder()
            while true {
                let chunk = stream.availableData
                if chunk.isEmpty { break }
                data.append(chunk)
                while let end = data.firstIndex(of: 10) {
                    if let event = try? decoder.decode(SpeechEvent.self, from: data[..<end]) {
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.worker === proc else { return }
                            self.receive(event)
                        }
                    }
                    data.removeSubrange(...end)
                }
                if data.count > 262144 { break }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.worker === proc else { return }
                self.stop()
                self.failed(
                    "Voice input stopped unexpectedly. Check your microphone and dictation language, or type a command."
                )
            }
        }
    }

    private func receive(_ event: SpeechEvent) {
        startup?.cancel()
        startup = nil
        switch event.kind {
        case .ready: break
        case .partial:
            latest = event.text
            if !suppressed { partial(latest) }
        case .lead:
            if !suppressed, let first = SpokenCommand(latest).early { lead(first) }
        case .prepare:
            if !suppressed { prepare(event.text) }
        case .final:
            let skip = suppressed
            latest = ""
            suppressed = false
            partial("")
            if !skip { dispatch(event.text) }
        case .error:
            stop()
            failed(event.text)
        }
    }

    func makeInput(_ format: AVAudioFormat) async throws -> SpeechInput {
        guard format.channelCount > 0, format.sampleRate > 0 else { throw Problem("Microphone unavailable.") }
        let id = generation
        let locale = Locale(identifier: localeID)
        guard
            await DictationTranscriber.installedLocales.contains(where: {
                $0.identifier.replacingOccurrences(of: "-", with: "_")
                    == localeID.replacingOccurrences(of: "-", with: "_")
            })
        else {
            throw Problem("Install dictation for \(localeID) in System Settings → Keyboard.")
        }
        let transcriber = DictationTranscriber(locale: locale, preset: .progressiveLongDictation)
        guard let target = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw Problem("Dictation format unavailable.")
        }
        let runner = SpeechAnalyzer(
            modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .whileInUse))
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        let input = try SpeechInput(from: format, to: target, stream: continuation) { [weak self] duration, db in
            DispatchQueue.main.async {
                guard let self, self.generation == id else { return }
                self.clock.audio(seconds: duration, db: db)
                self.advance()
            }
        }
        try await runner.prepareToAnalyze(in: target)
        guard generation == id else { throw CancellationError() }
        source = input
        analyzer = runner
        results = Task { [weak self] in
            do {
                for try await r in transcriber.results {
                    guard let self, generation == id else { return }
                    let end = r.range.end.seconds
                    if end <= boundary + 0.002 || (boundary > 0 && clock.lastVoice <= boundary) { continue }
                    let value = String(r.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    let phrase = [finalized, value].filter { !$0.isEmpty }.joined(separator: " ")
                    if r.isFinal { finalized = phrase }
                    if !phrase.isEmpty && phrase != clock.phrase.text {
                        clock.transcript(phrase)
                        preparing = false
                        if !suppressed { partial(phrase) }
                    }
                }
            } catch {
                if let self, generation == id {
                    stop()
                    failed(error.localizedDescription)
                }
            }
        }
        try await runner.start(inputSequence: stream)
        return input
    }

    private func advance() {
        guard !finishing, !clock.phrase.words.isEmpty else { return }
        if !suppressed {
            if !proposed, clock.stable >= 0.075, let first = clock.phrase.early {
                proposed = true
                lead(first)
            }
            if !preparing, !clock.phrase.incomplete, clock.quiet > 0.13, clock.stable > 0.18 {
                preparing = true
                prepare(clock.phrase.text)
            }
        }
        guard clock.ended, let runner = analyzer else { return }
        let cut = clock.now
        let id = generation
        finishing = true
        Task {
            // Flush the current phrase without stopping the microphone or losing the next words.
            do { try await runner.finalize(through: CMTime(seconds: cut, preferredTimescale: 48000)) } catch {
                guard id == generation else { return }
                stop()
                failed(error.localizedDescription)
                return
            }
            await Task.yield()
            guard id == generation else { return }
            let command = clock.phrase
            // The finalizer may have produced the rest of a word. Keep listening if
            // this changes a complete command into an unfinished phrase.
            if !clock.ended {
                finishing = false
                return
            }
            let skip = suppressed
            boundary = cut
            finalized = ""
            clock.transcript("")
            suppressed = false
            finishing = false
            proposed = false
            preparing = false
            partial("")
            if !skip && !command.words.isEmpty { dispatch(command.text) }
        }
    }

    func discardPhrase() {
        if !clock.phrase.words.isEmpty || !latest.isEmpty { suppressed = true }
        partial("")
    }

    func stop() {
        generation += 1
        startup?.cancel()
        startup = nil
        let process = worker
        worker = nil
        latest = ""
        try? control?.fileHandleForWriting.close()
        control = nil
        if process?.isRunning == true { process?.terminate() }
        source?.finish()
        source = nil
        results?.cancel()
        results = nil
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        analyzer = nil
        finalized = ""
        clock = UtteranceClock()
        boundary = 0
        finishing = false
        proposed = false
        preparing = false
        suppressed = false
        partial("")
    }
}
