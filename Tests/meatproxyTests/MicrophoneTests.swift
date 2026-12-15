import AVFoundation
import XCTest

@testable import meatproxy

final class MicrophoneTests: XCTestCase {
    @MainActor func testWorkerExitLeavesKeyboardAvailable() async throws {
        let desktop = TestDesktop()
        let session = Session(desktop: desktop)
        session.connected = true
        session.listening = true
        session.compact = true
        try session.voice.launchWorker(URL(fileURLWithPath: "/usr/bin/false"), arguments: [])
        for _ in 0..<120 where session.listening { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(session.listening)
        XCTAssertFalse(session.compact)
        XCTAssertTrue(session.message.contains("Voice input stopped"))
        XCTAssertTrue(session.connected)
        session.submit("Scroll down")
        for _ in 0..<100 where session.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(desktop.received, [Action(op: .scroll, amount: -560)])
    }

    @MainActor func testWorkerEventsAndRestart() async throws {
        let voice = Voice()
        var results = [String]()
        let command = "Open Safari and search Google for Rome"
        voice.partial = { if !$0.isEmpty { results.append($0) } }
        voice.lead = { results.append($0.action.value ?? "") }
        voice.dispatch = { results.append($0) }
        voice.failed = { results.append($0) }
        let events: [SpeechEvent] = [
            .init(kind: .partial, text: command), .init(kind: .lead, text: ""),
            .init(kind: .final, text: command), .init(kind: .error, text: "Audio unavailable"),
        ]
        let payload = try events.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }.joined(
            separator: "\n")
        let echo = URL(fileURLWithPath: "/bin/echo")
        try voice.launchWorker(echo, arguments: [payload])
        voice.stop()
        try voice.launchWorker(echo, arguments: [payload])
        for _ in 0..<120 where results.count < 4 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(results, [command, "Safari", command, "Audio unavailable"])
        voice.stop()
    }

    func testMicrophoneFrames() throws {
        let format = try XCTUnwrap(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: true))
        let source = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 320))
        source.frameLength = 320
        for n in 0..<320 { source.floatChannelData?[0][n] = 0.125 }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 16000), presentationTimeStamp: .zero, decodeTimeStamp: .invalid
        )
        var sample: CMSampleBuffer?
        XCTAssertEqual(
            CMSampleBufferCreate(
                allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil,
                refcon: nil, formatDescription: format.formatDescription, sampleCount: 320,
                sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0,
                sampleSizeArray: nil, sampleBufferOut: &sample), noErr)
        let packet = try XCTUnwrap(sample)
        XCTAssertNil(Microphone.pcm(packet, format: format))
        XCTAssertEqual(
            CMSampleBufferSetDataBufferFromAudioBufferList(
                packet, blockBufferAllocator: kCFAllocatorDefault,
                blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0, bufferList: source.audioBufferList),
            noErr)
        XCTAssertEqual(CMSampleBufferSetDataReady(packet), noErr)
        let changed = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
        XCTAssertNil(Microphone.pcm(packet, format: changed))
        let audio = try XCTUnwrap(Microphone.pcm(packet, format: format))
        XCTAssertEqual(audio.frameLength, 320)
        XCTAssertEqual(audio.floatChannelData?[0][45], 0.125)
    }

    @MainActor func testUnavailableLocale() async throws {
        let voice = Voice()
        voice.localeID = "zz-ZZ"
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
        do {
            _ = try await voice.makeInput(format)
            XCTFail("Missing dictation must not start")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("zz-ZZ"))
        }
        voice.stop()
    }
}
