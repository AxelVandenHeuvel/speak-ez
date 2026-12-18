import AVFoundation
import Foundation
import SpeakEzKit
import Testing

@testable import SpeakEz

/// Deliberately retain the callbacks after stop so tests can simulate a
/// buffer or configuration change already in flight on a system queue.
@MainActor
private final class TestInput: MicrophoneInput {
    enum Failure: Error { case unavailable }
    var shouldFail = false
    var stopped = false
    var receive: (@Sendable (AudioSegment) -> Void)?
    var changed: (@Sendable () -> Void)?

    func start(
        receive: @escaping @Sendable (AudioSegment) -> Void,
        configurationChanged: @escaping @Sendable () -> Void
    ) throws {
        self.receive = receive
        changed = configurationChanged
        if shouldFail { throw Failure.unavailable }
    }

    func stop() { stopped = true }

    func send(rate: Double, sample: Float = 0.25) {
        receive?(AudioSegment(samples: Array(repeating: sample, count: Int(rate / 10)), sampleRate: rate))
    }
}

@MainActor
struct AudioRecorderTests {
    private func drainCallbacks() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private func waitUntil(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !ready() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(ready())
    }

    /// Exercise the actual input tap with synthetic data. Manual rendering
    /// never requests microphone access or opens a physical input device.
    @Test(arguments: [24_000.0, 48_000.0])
    func nativeTap(rate: Double) async throws {
        let engine = AVAudioEngine()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let frames: AVAudioFrameCount = 4_096
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: frames)
        let input = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        input.frameLength = frames
        let data = try #require(input.floatChannelData)
        data[0].update(repeating: 0.25, count: Int(frames))
        let configured = engine.inputNode.setManualRenderingInputPCMFormat(format) { count in
            input.frameLength = count
            return input.audioBufferList
        }
        try #require(configured)
        engine.connect(engine.inputNode, to: engine.mainMixerNode, format: format)
        let output = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        let recorder = AudioRecorder { EngineInput(engine: engine) }
        try recorder.start()
        defer { recorder.discard() }
        for _ in 0..<8 {
            let status = try engine.renderOffline(frames, to: output)
            try #require(status == .success)
        }
        try await waitUntil { recorder.capturedDuration > 0 }
        let segments = recorder.stop()
        #expect(segments.map(\.sampleRate) == [rate])
        #expect(segments.first?.samples.contains(0.25) == true)
    }

    @Test func nativeBufferRate() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2))
        pcm.frameLength = 2
        let samples = try #require(pcm.floatChannelData)
        samples[0][0] = 0.25
        samples[0][1] = -0.5
        let segment = try #require(AudioSegment.mono(pcm))
        #expect(segment.sampleRate == 24_000)
        #expect(segment.samples == [0.25, -0.5])
    }

    @Test func eachPressUsesNewInput() async throws {
        var inputs: [TestInput] = []
        let recorder = AudioRecorder {
            let input = TestInput()
            inputs.append(input)
            return input
        }
        for (index, rate) in [48_000.0, 24_000, 48_000].enumerated() {
            try recorder.start()
            try #require(inputs.count == index + 1)
            #expect(recorder.capturedDuration == 0)
            inputs[index].send(rate: rate)
            await drainCallbacks()
            let segments = recorder.stop()
            #expect(segments.map(\.sampleRate) == [rate])
            #expect(recorder.capturedDuration == 0.1)
            #expect(inputs[index].stopped)
        }
    }

    @Test func deviceSwitchKeepsBothSidesAndIgnoresOldInput() async throws {
        let builtIn = TestInput()
        let airPods = TestInput()
        var starts = 0
        let recorder = AudioRecorder {
            starts += 1
            return starts == 1 ? builtIn : airPods
        }
        try recorder.start()
        builtIn.send(rate: 48_000)
        builtIn.changed?()
        builtIn.changed?()
        try await waitUntil { airPods.receive != nil }
        #expect(builtIn.stopped)
        builtIn.send(rate: 48_000)
        airPods.send(rate: 24_000)
        await drainCallbacks()
        #expect(starts == 2)
        #expect(recorder.levelTimeline().levels.map(\.end) == [0.1, 0.2])
        let preview = recorder.audio(from: 0.05, to: 0.15)
        #expect(preview.map { $0.samples.count } == [2_400, 1_200])
        let segments = recorder.stop()
        #expect(segments.map(\.sampleRate) == [48_000, 24_000])
        #expect(segments.map { $0.samples.count } == [4_800, 2_400])
        #expect(airPods.stopped)
    }

    @Test func bufferRateChangesWithoutNotification() async throws {
        let input = TestInput()
        let recorder = AudioRecorder { input }
        try recorder.start()
        input.send(rate: 24_000)
        input.send(rate: 48_000)
        await drainCallbacks()
        #expect(recorder.capturedDuration == 0.2)
        #expect(recorder.stop().map(\.sampleRate) == [24_000, 48_000])
    }

    @Test func failedStartAndStaleCallbacksCannotAffectNextHold() async throws {
        let failed = TestInput()
        failed.shouldFail = true
        let next = TestInput()
        let recorder = AudioRecorder { failed.stopped ? next : failed }
        #expect(throws: TestInput.Failure.unavailable) { try recorder.start() }
        #expect(failed.stopped)
        failed.send(rate: 24_000)
        failed.changed?()
        try recorder.start()
        next.send(rate: 48_000)
        await drainCallbacks()
        #expect(!next.stopped)
        #expect(recorder.stop().map(\.sampleRate) == [48_000])
    }

    @Test func missingAudioDiffersFromASilentRecording() async throws {
        let input = TestInput()
        let recorder = AudioRecorder { input }
        try recorder.start()
        #expect(recorder.stop().isEmpty)
        try recorder.start()
        input.send(rate: 24_000, sample: 0)
        await drainCallbacks()
        #expect(!recorder.stop().isEmpty)
        #expect(!PreviewStream.containsSpeech(recorder.levelTimeline().levels))
    }

    @Test func releaseDuringReconnectionDoesNotReopenMicrophone() async throws {
        let first = TestInput()
        let unavailable = TestInput()
        unavailable.shouldFail = true
        var starts = 0
        let recorder = AudioRecorder {
            starts += 1
            return starts == 1 ? first : unavailable
        }
        try recorder.start()
        first.send(rate: 48_000)
        first.changed?()
        try await waitUntil { unavailable.stopped }
        #expect(recorder.stop().map(\.sampleRate) == [48_000])
        try await Task.sleep(for: .milliseconds(150))
        #expect(starts == 2)
    }

    @Test func unrecoverableDisconnectPreservesExistingAudio() async throws {
        let first = TestInput()
        var retries = 0
        let recorder = AudioRecorder {
            if !first.stopped { return first }
            retries += 1
            let input = TestInput()
            input.shouldFail = true
            return input
        }
        var failures = 0
        recorder.onFailure = { _ in failures += 1 }
        try recorder.start()
        first.send(rate: 24_000)
        first.changed?()
        try await waitUntil { failures > 0 }
        #expect(retries == 3)
        #expect(failures == 1)
        let saved = recorder.stop()
        #expect(saved.map(\.sampleRate) == [24_000])
        #expect(saved.first?.samples.count == 2_400)
    }
}
