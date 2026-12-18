import AVFoundation
import Foundation
import SpeakEzKit

/// One stretch of captured audio at a fixed sample rate.
/// A recording is a list of segments because the input device (and with it the
/// sample rate) can change mid-recording, for example when AirPods connect.
struct AudioSegment: Sendable {
    let samples: [Float]  // mono
    let sampleRate: Double

    /// The audio between two recording times, across segments.
    static func slice(_ segments: [AudioSegment], from start: Double, to end: Double)
        -> [AudioSegment]
    {
        var result: [AudioSegment] = []
        var segmentStart = 0.0
        for segment in segments {
            let segmentEnd = segmentStart + Double(segment.samples.count) / segment.sampleRate
            defer { segmentStart = segmentEnd }
            guard segmentEnd > start, segmentStart < end else { continue }
            let first = max(0, Int(((start - segmentStart) * segment.sampleRate).rounded()))
            let last = min(
                segment.samples.count, Int(((end - segmentStart) * segment.sampleRate).rounded()))
            guard first < last else { continue }
            result.append(
                AudioSegment(
                    samples: Array(segment.samples[first..<last]), sampleRate: segment.sampleRate))
        }
        return result
    }
}

/// Each press, and each device switch during a press, gets a fresh input.
/// AVAudioEngine can keep the previous device's format even after it stops.
@MainActor
protocol MicrophoneInput: AnyObject {
    func start(
        receive: @escaping @Sendable (AudioSegment) -> Void,
        configurationChanged: @escaping @Sendable () -> Void
    ) throws
    func stop()
}

@MainActor
final class EngineInput: MicrophoneInput {
    private let engine: AVAudioEngine
    private var observer: NSObjectProtocol?
    private var tapInstalled = false

    enum InputError: Error { case unavailable }

    init(engine: AVAudioEngine = AVAudioEngine()) {
        self.engine = engine
    }

    func start(
        receive: @escaping @Sendable (AudioSegment) -> Void,
        configurationChanged: @escaping @Sendable () -> Void
    ) throws {
        let input = engine.inputNode
        let hardware = input.inputFormat(forBus: 0)
        guard hardware.sampleRate.isFinite, hardware.sampleRate > 0, hardware.channelCount > 0 else {
            throw InputError.unavailable
        }

        // Let the input node negotiate its native format. Forcing a cached
        // output format (e.g. 48 kHz on a 24 kHz mic) can raise an exception.
        let consume: @Sendable (AVAudioPCMBuffer) -> Void = { buffer in
            if let segment = AudioSegment.mono(buffer) { receive(segment) }
        }
        #if compiler(>=6.4)
            if #available(macOS 27, *) {
                try input.installAudioTap(onBus: 0, bufferSize: 4096, format: nil) { buffer, _ in
                    consume(AVAudioPCMBuffer(copying: buffer))
                }
            } else {
                input.installTap(onBus: 0, bufferSize: 4096, format: nil) { @Sendable buffer, _ in
                    consume(buffer)
                }
            }
        #else
            input.installTap(onBus: 0, bufferSize: 4096, format: nil) { @Sendable buffer, _ in
                consume(buffer)
            }
        #endif
        tapInstalled = true
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { _ in configurationChanged() }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        if tapInstalled { engine.inputNode.removeTap(onBus: 0) }
        tapInstalled = false
        if engine.isRunning { engine.stop() }
    }
}

extension AudioSegment {
    /// Use the delivered buffer's rate, even if the device changed while
    /// starting. Convert to 16 kHz only once in TranscriptionService.
    static func mono(_ buffer: AVAudioPCMBuffer) -> AudioSegment? {
        let channels = Int(buffer.format.channelCount)
        let frames = Int(buffer.frameLength)
        let rate = buffer.format.sampleRate
        guard frames > 0, channels > 0, rate.isFinite, rate > 0,
            let data = buffer.floatChannelData
        else { return nil }
        let stride = buffer.stride
        var mono = [Float](repeating: 0, count: frames)
        for channel in 0..<channels {
            for frame in 0..<frames {
                mono[frame] += data[channel][frame * stride]
            }
        }
        if channels > 1 {
            let scale = 1 / Float(channels)
            for frame in 0..<frames { mono[frame] *= scale }
        }
        return AudioSegment(samples: mono, sampleRate: rate)
    }
}

/// Serialize capture state with the controller. The audio thread copies
/// its samples before returning, and never mutates a new recording.
@MainActor
final class AudioRecorder {
    private let makeInput: () -> any MicrophoneInput
    private var input: (any MicrophoneInput)?
    private var generation: UInt64 = 0
    private var recovery: Task<Void, Never>?
    private var segments: [AudioSegment] = []
    private var currentSamples: [Float] = []
    private var currentRate: Double = 0
    private var levels: [PreviewStream.LevelChunk] = []
    private(set) var capturedDuration: TimeInterval = 0

    var onLevel: (@MainActor @Sendable (Float) -> Void)?
    var onFailure: (@MainActor @Sendable (String) -> Void)?

    init(makeInput: @escaping () -> any MicrophoneInput = { EngineInput() }) {
        self.makeInput = makeInput
    }

    func start() throws {
        discard()
        try startInput()
    }

    private func startInput() throws {
        let source = makeInput()
        input = source
        let id = generation
        do {
            try source.start(
                receive: { [weak self] segment in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, id == generation else { return }
                        append(segment)
                    }
                },
                configurationChanged: { [weak self] in
                    // Never tear down an engine on its notification queue.
                    DispatchQueue.main.async { [weak self] in
                        guard let self, id == generation else { return }
                        recoverInput()
                    }
                })
        } catch {
            stopInput()
            throw error
        }
    }

    private func stopInput() {
        generation &+= 1
        input?.stop()
        input = nil
    }

    func stop() -> [AudioSegment] {
        recovery?.cancel()
        recovery = nil
        stopInput()
        sealCurrentSegment()
        defer { segments = [] }
        return segments
    }

    func discard() {
        recovery?.cancel()
        recovery = nil
        stopInput()
        segments = []
        currentSamples = []
        currentRate = 0
        levels = []
        capturedDuration = 0
    }

    func levelTimeline() -> (levels: [PreviewStream.LevelChunk], captured: Double) {
        (levels, capturedDuration)
    }

    func audio(from start: Double, to end: Double) -> [AudioSegment] {
        var all = segments
        if !currentSamples.isEmpty {
            all.append(AudioSegment(samples: currentSamples, sampleRate: currentRate))
        }
        return AudioSegment.slice(all, from: start, to: end)
    }

    private func append(_ segment: AudioSegment) {
        guard !segment.samples.isEmpty, segment.sampleRate.isFinite, segment.sampleRate > 0 else { return }
        if segment.sampleRate != currentRate {
            sealCurrentSegment()
            currentRate = segment.sampleRate
        }
        currentSamples.append(contentsOf: segment.samples)
        capturedDuration += Double(segment.samples.count) / segment.sampleRate
        let db = PreviewStream.decibels(of: segment.samples)
        levels.append(.init(end: capturedDuration, decibels: db))
        onLevel?(max(0, min(1, (db + 50) / 50)))
    }

    private func sealCurrentSegment() {
        guard !currentSamples.isEmpty else { return }
        segments.append(AudioSegment(samples: currentSamples, sampleRate: currentRate))
        currentSamples = []
    }

    private func recoverInput() {
        NSLog("AudioRecorder: input changed, reconnecting")
        stopInput()
        sealCurrentSegment()
        recovery?.cancel()
        recovery = Task { [weak self] in
            for attempt in 1...3 {
                if attempt > 1 { try? await Task.sleep(for: .milliseconds(100)) }
                guard let self, !Task.isCancelled else { return }
                do {
                    try startInput()
                    return
                } catch {
                    NSLog("AudioRecorder: reconnect attempt %d failed: %@", attempt, "\(error)")
                }
            }
            self?.onFailure?("The microphone was interrupted")
        }
    }
}
