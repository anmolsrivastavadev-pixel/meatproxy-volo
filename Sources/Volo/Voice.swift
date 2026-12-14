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

    // Called serially by the audio tap. Each yielded buffer has its own storage.
    func append(_ buffer: AVAudioPCMBuffer) {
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
    private let engine = AVAudioEngine()
    private var analyzer: SpeechAnalyzer?
    private var source: SpeechInput?
    private var results: Task<Void, Never>?
    private var generation = 0
    private var tapped = false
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
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw Problem("Enable microphone access in Privacy & Security.")
        }
        guard generation == current else { throw CancellationError() }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        do {
            let feeder = try await makeInput(format)
            guard generation == current else { throw CancellationError() }
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in feeder.append(buffer) }
            tapped = true
            engine.prepare()
            try engine.start()
        } catch {
            if current == generation { stop() }
            throw error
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
        if !clock.phrase.words.isEmpty { suppressed = true }
        partial("")
    }

    func stop() {
        generation += 1
        if tapped {
            engine.inputNode.removeTap(onBus: 0)
            tapped = false
        }
        if engine.isRunning { engine.stop() }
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
