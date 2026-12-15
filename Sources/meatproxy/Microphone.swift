import AVFoundation
import Foundation

/// A serial capture delegate avoids installing an audio-engine tap with a stale
/// hardware format when the user connects or disconnects a headset.
final class Microphone: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "meatproxy.microphone", qos: .userInitiated)
    private let session = AVCaptureSession()
    private let input: SpeechInput
    private let format: AVAudioFormat
    private let report: @Sendable (String) -> Void
    private var observer: NSObjectProtocol?
    private var received = false
    private var failed = false

    init(input: SpeechInput, format: AVAudioFormat, report: @escaping @Sendable (String) -> Void) {
        self.input = input
        self.format = format
        self.report = report
    }

    private func fail(_ message: String) {
        guard !failed else { return }
        failed = true
        report(message)
    }

    func start() {
        queue.async { [self] in
            guard let device = AVCaptureDevice.default(for: .audio), device.isConnected else {
                return fail("No microphone found. Choose an input in System Settings → Sound.")
            }
            do {
                let source = try AVCaptureDeviceInput(device: device)
                guard session.canAddInput(source) else { return fail("Cannot open the selected microphone.") }
                session.addInput(source)
                let output = AVCaptureAudioDataOutput()
                guard session.canAddOutput(output) else { return fail("Audio capture is unavailable.") }
                session.addOutput(output)
                output.audioSettings = [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: format.sampleRate,
                    AVNumberOfChannelsKey: 1,
                    AVLinearPCMBitDepthKey: 32,
                    AVLinearPCMIsFloatKey: true,
                    AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsNonInterleaved: false,
                ]
                output.setSampleBufferDelegate(self, queue: queue)
                observer = NotificationCenter.default.addObserver(
                    forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil
                ) { [weak self] _ in
                    self?.queue.async { [weak self] in
                        self?.fail("Audio capture stopped. Check the microphone and retry.")
                    }
                }
                session.startRunning()
                guard session.isRunning else { return fail("The microphone could not start.") }
                queue.asyncAfter(deadline: .now() + 5) { [weak self] in
                    if let self, !self.received {
                        self.fail("No audio input. Choose a working microphone in System Settings → Sound.")
                    }
                }
            } catch {
                fail(error.localizedDescription)
            }
        }
    }

    static func pcm(_ sample: CMSampleBuffer, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let count = CMSampleBufferGetNumSamples(sample)
        guard count > 0, count <= 65536, CMSampleBufferDataIsReady(sample),
            let desc = CMSampleBufferGetFormatDescription(sample),
            let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee,
            asbd.mFormatID == kAudioFormatLinearPCM, asbd.mChannelsPerFrame == 1,
            asbd.mSampleRate == format.sampleRate, asbd.mBytesPerFrame == 4,
            asbd.mBitsPerChannel == 32, asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0,
            asbd.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))
        else { return nil }
        buffer.frameLength = AVAudioFrameCount(count)
        guard
            CMSampleBufferCopyPCMDataIntoAudioBufferList(
                sample, at: 0, frameCount: Int32(count),
                into: buffer.mutableAudioBufferList) == noErr
        else { return nil }
        return buffer
    }

    func captureOutput(
        _ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        guard !failed else { return }
        guard let buffer = Self.pcm(sample, format: format) else {
            return fail("The microphone format changed. Select an audio input and try again.")
        }
        if !received {
            received = true
            Task { @MainActor in SpeechEvent.emit(.ready, "") }
        }
        input.append(buffer)
    }
}

/// Only transcript events travel over the pipe. There is no desktop session
/// or Codex connection in the worker, and no audio file is written.
struct SpeechEvent: Codable {
    enum Kind: String, Codable { case ready, partial, lead, prepare, final, error }
    let kind: Kind
    let text: String

    @MainActor static func emit(_ kind: Kind, _ text: String) {
        do {
            var line = try JSONEncoder().encode(SpeechEvent(kind: kind, text: text))
            line.append(10)
            try FileHandle.standardOutput.write(contentsOf: line)
        } catch { exit(1) }
    }
}

@MainActor enum VoiceWorker {
    static func run(locale: String) -> Never {
        // EOF from the owning app also stops capture if that app exits unexpectedly.
        DispatchQueue.global().async {
            while !FileHandle.standardInput.availableData.isEmpty {}
            exit(0)
        }
        let voice = Voice()
        voice.localeID = locale
        voice.partial = { if !$0.isEmpty { SpeechEvent.emit(.partial, $0) } }
        voice.lead = { _ in SpeechEvent.emit(.lead, "") }
        voice.prepare = { SpeechEvent.emit(.prepare, $0) }
        voice.dispatch = { SpeechEvent.emit(.final, $0) }
        voice.failed = {
            SpeechEvent.emit(.error, $0)
            exit(1)
        }
        Task { @MainActor in
            do {
                guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
                    throw Problem("Enable microphone access for meatproxy in Privacy & Security.")
                }
                guard
                    let format = AVAudioFormat(
                        commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: true)
                else {
                    throw Problem("Could not configure microphone audio.")
                }
                let input = try await voice.makeInput(format)
                let microphone = Microphone(input: input, format: format) { message in
                    Task { @MainActor in voice.failed(message) }
                }
                voice.microphone = microphone
                microphone.start()
            } catch { voice.failed(error.localizedDescription) }
        }
        withExtendedLifetime(voice) { RunLoop.main.run() }
        exit(0)
    }
}
