import AVFoundation
import FluidAudio
import Foundation
import SpeakEzKit

/// Owns the Parakeet models: downloads them on first launch, keeps them warm
/// in memory, and turns recorded audio segments into text.
actor TranscriptionService {
    typealias Status = SetupState.SpeechModel
    private(set) var status: Status = .notLoaded
    private var manager: AsrManager?
    private let converter = AudioConverter()

    /// Called whenever `status` changes, on the main actor (drives menu UI).
    private let onStatus: @MainActor @Sendable (Status) -> Void

    init(onStatus: @escaping @MainActor @Sendable (Status) -> Void) {
        self.onStatus = onStatus
    }

    private func setStatus(_ new: Status) async {
        guard status != new else { return }
        status = new
        await onStatus(new)
    }

    /// Downloads (first run only) and loads the models, then runs a dummy
    /// inference so CoreML finishes ANE compilation before the first real use.
    func warmUp() async {
        guard status.canStart else { return }
        do {
            let cached = AsrModels.modelsExist(
                at: AsrModels.defaultCacheDirectory(for: .v3), version: .v3)
            await setStatus(cached ? .loading : .downloading(percent: 0))
            let models = try await loadModels()
            await setStatus(.loading)
            let asrManager = AsrManager(config: .default)
            try await asrManager.loadModels(models)
            manager = asrManager

            // One second of silence forces the CoreML graph to fully compile.
            var state = TdtDecoderState.make()
            _ = try await asrManager.transcribe(
                [Float](repeating: 0, count: 16_000), decoderState: &state)
            await setStatus(.ready)
        } catch {
            manager = nil
            await setStatus(.failed(error.localizedDescription))
        }
    }

    /// FluidAudio reports byte progress from a URL session callback. Keep
    /// only the latest snapshot if the UI is busy, even on a fast network.
    private func loadModels() async throws -> AsrModels {
        let (events, continuation) = AsyncStream.makeStream(
            of: DownloadProgress.self, bufferingPolicy: .bufferingNewest(1))
        let reporting = Task {
            for await event in events {
                guard !Task.isCancelled, case .downloading = status else { return }
                switch event.phase {
                case .listing: continue
                case .downloading:
                    // FluidAudio 0.15.5 reserves the second half of a repo
                    // load for compilation. Show the download on its own.
                    await setStatus(status.advancingDownload(to: event.fractionCompleted * 2))
                case .compiling:
                    await setStatus(.loading)
                }
            }
        }
        defer {
            continuation.finish()
            reporting.cancel()
        }
        return try await AsrModels.downloadAndLoad(version: .v3) { progress in
            continuation.yield(progress)
        }
    }

    /// Transcribes a full recording in one shot. Segments may have different
    /// sample rates; each is resampled to 16 kHz and concatenated.
    /// FluidAudio handles long recordings internally with overlapping
    /// windows, so no chunking happens on our side: hand-rolled chunking
    /// split words at the seams and mangled the transcript.
    func transcribe(_ segments: [AudioSegment]) async throws -> String {
        guard let manager else {
            throw TranscriptionError.modelsNotReady
        }
        var samples16k = try resampled(segments)
        guard !samples16k.isEmpty else { return "" }

        // Half a second of trailing silence: without right context the
        // decoder tends to swallow the final word.
        samples16k.append(contentsOf: [Float](repeating: 0, count: 8000))

        var state = TdtDecoderState.make()
        let result = try await manager.transcribe(samples16k, decoderState: &state)
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Audio on each side of a piece that its transcription also hears.
    static let cutContext = 2.5

    /// Transcribes a recording cut at `cuts` (seconds, inside pauses; see
    /// `PreviewStream.finalCuts`), one model pass per piece. Recordings
    /// longer than one model window otherwise get split blindly inside the
    /// model, which can drop the word at the seam.
    ///
    /// Each pass also hears `cutContext` seconds of audio on both sides of
    /// its piece and keeps only the words that start inside the piece. A
    /// piece heard alone looks like a whole utterance to the model, which
    /// then ends it with a period and capitalizes the next ("the keyboard
    /// mods. That I want to do"); with the surrounding speech in its ears
    /// it punctuates the seam like any other point in a sentence.
    func transcribe(_ segments: [AudioSegment], cuts: [Double], fixCapitalization: Bool = true) async throws
        -> String
    {
        guard !cuts.isEmpty else { return try await transcribe(segments) }
        guard let manager else { throw TranscriptionError.modelsNotReady }
        let samples = try resampled(segments)
        let rate = 16_000.0
        let duration = Double(samples.count) / rate
        let bounds = [0] + cuts + [duration]
        var text = ""
        for (start, end) in zip(bounds, bounds.dropFirst()) {
            let isLastPiece = end >= duration
            let windowStart = max(0, start - Self.cutContext)
            let windowEnd = isLastPiece ? duration : min(duration, end + Self.cutContext)
            var window = Array(
                samples[
                    min(samples.count, Int(windowStart * rate))..<min(samples.count, Int(windowEnd * rate))])
            guard !window.isEmpty else { continue }
            // As in `transcribe`: the end of the recording needs trailing
            // silence or the decoder swallows the last word.
            if windowEnd >= duration { window.append(contentsOf: [Float](repeating: 0, count: 8000)) }

            var state = TdtDecoderState.make()
            let result = try await manager.transcribe(window, decoderState: &state)
            if let timings = result.tokenTimings, !timings.isEmpty {
                let words = buildWordTimings(from: timings)
                let piece = words.filter { word in
                    let time = windowStart + word.startTime
                    return time >= start - 0.05 && (isLastPiece || time < end)
                }
                .map(\.word)
                .joined(separator: " ")
                // This pass's version of the last word before the cut.
                let heardBefore = words.last { windowStart + $0.startTime < start - 0.05 }?.word
                text = PreviewStream.joiningPiece(
                    piece, after: text, heardBefore: heardBefore, fixCapitalization: fixCapitalization)
            } else {
                // No timings to tell the context apart: the piece alone.
                let piece = try await transcribe(AudioSegment.slice(segments, from: start, to: end))
                text = PreviewStream.joined(text, piece, fixCapitalization: fixCapitalization)
            }
        }
        return text
    }

    /// A quick transcription of recent audio for the live preview, or nil
    /// when the models are not loaded yet. Same model as the final pass.
    func preview(_ segments: [AudioSegment]) async -> [PreviewStream.HeardWord]? {
        guard let manager, var samples = try? resampled(segments), !samples.isEmpty else {
            return nil
        }
        // As in `transcribe`: trailing silence so the last word is not lost.
        samples.append(contentsOf: [Float](repeating: 0, count: 8000))
        var state = TdtDecoderState.make()
        guard let result = try? await manager.transcribe(samples, decoderState: &state) else {
            return nil
        }
        guard let timings = result.tokenTimings, !timings.isEmpty else {
            // No timings: words without times (the stream then never commits
            // mid-speech, which is safe).
            return result.text.split(whereSeparator: \.isWhitespace).map {
                PreviewStream.HeardWord(text: String($0), start: 0, end: .infinity)
            }
        }
        return buildWordTimings(from: timings).map {
            PreviewStream.HeardWord(text: $0.word, start: $0.startTime, end: $0.endTime)
        }
    }

    private func resampled(_ segments: [AudioSegment]) throws -> [Float] {
        var samples16k: [Float] = []
        for segment in segments {
            if segment.sampleRate == 16_000 {
                samples16k.append(contentsOf: segment.samples)
            } else {
                samples16k.append(
                    contentsOf: try converter.resample(
                        segment.samples, from: segment.sampleRate))
            }
        }
        return samples16k
    }
}

enum TranscriptionError: LocalizedError {
    case modelsNotReady

    var errorDescription: String? {
        switch self {
        case .modelsNotReady:
            return "The speech model is still loading"
        }
    }
}
