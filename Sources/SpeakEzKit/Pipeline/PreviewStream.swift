import Foundation

/// Decides what the live preview transcribes, and keeps what it has heard
/// steady.
///
/// Text heard before a pause is committed and never changes again; only the
/// words since the last pause (the tail) are re-transcribed, and only while
/// there is new speech. Silence costs nothing and moves nothing, and a long
/// dictation keeps all of its text instead of losing its start.
///
/// Times are seconds into the recording. Pure logic: the caller supplies the
/// loudness of the captured audio and runs the transcriptions it asks for.
public struct PreviewStream: Sendable {
    /// The loudness of one stretch of captured audio, ending at `end`
    /// (it starts where the previous chunk ended).
    public struct LevelChunk: Equatable, Sendable {
        public var end: Double
        public var decibels: Float

        public init(end: Double, decibels: Float) {
            self.end = end
            self.decibels = decibels
        }
    }

    /// A transcription to run. When `commits` is true its text becomes
    /// permanent and the tail restarts at `to`.
    public struct Pass: Equatable, Sendable {
        public var from: Double
        public var to: Double
        public var commits: Bool
    }

    /// Text heard before the last pause; never changes.
    public private(set) var committed = ""
    /// Where the audio after the committed text starts.
    public private(set) var committedEnd: Double = 0
    /// What the last pass heard since `committedEnd`.
    public private(set) var tail = ""
    /// How far the tail has been transcribed.
    private var transcribedThrough: Double = 0

    /// Silence this long after speech commits the tail.
    static let pauseToCommit = 0.6
    /// Audio kept after the last speech before committing, so a pass has
    /// heard the end of the last word.
    static let trailingAudio = 0.3
    /// Minimum new audio before another pass is worth running.
    static let minimumNewAudio = 0.35
    /// A tail this long without a pause is committed at its quietest point,
    /// so a pass never grows past one model window (15 s).
    static let maximumTail = 12.0

    public init() {}

    /// Everything heard so far, committed text first.
    public var text: String {
        Self.join(committed, tail)
    }

    /// The next transcription to run given the audio captured so far, or nil
    /// to leave the preview as it is. May commit the tail first (after a
    /// pause it has already been fully heard).
    public mutating func nextPass(levels: [LevelChunk], now: Double) -> Pass? {
        let threshold = Self.speechThreshold(levels)
        guard let lastSpeech = levels.last(where: { $0.end > committedEnd && $0.decibels >= threshold })
        else { return nil }
        let speechEnd = lastSpeech.end
        let heardTo = min(now, speechEnd + Self.trailingAudio)

        if transcribedThrough >= heardTo {
            // All speech so far is reflected in the tail.
            if now - speechEnd >= Self.pauseToCommit, !tail.isEmpty {
                committed = Self.join(committed, tail)
                tail = ""
                committedEnd = transcribedThrough
            }
            return nil
        }
        guard now - transcribedThrough >= Self.minimumNewAudio || speechEnd + Self.trailingAudio <= now
        else { return nil }

        if now - committedEnd > Self.maximumTail {
            let split = Self.quietestPoint(
                levels, from: committedEnd + Self.maximumTail / 2, to: now - 1)
            if let split { return Pass(from: committedEnd, to: split, commits: true) }
        }
        return Pass(from: committedEnd, to: now, commits: false)
    }

    /// Records what a pass heard. Results for a stale tail are ignored.
    public mutating func received(_ heard: String, for pass: Pass) {
        guard pass.from == committedEnd else { return }
        let heard = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        if pass.commits {
            committed = Self.join(committed, heard)
            tail = ""
            committedEnd = pass.to
            transcribedThrough = pass.to
        } else {
            tail = heard
            transcribedThrough = pass.to
        }
    }

    /// Joins transcripts of consecutive stretches of audio (see `join`).
    public static func joined(_ head: String, _ next: String) -> String {
        join(head, next)
    }

    /// Joins committed text and what follows it. Mid-sentence continuations
    /// lose the capital the model gives every fresh stretch of audio.
    static func join(_ head: String, _ next: String) -> String {
        guard !head.isEmpty else { return next }
        guard !next.isEmpty else { return head }
        let endsSentence = head.last.map { ".?!".contains($0) } ?? false
        return head + " " + (endsSentence ? next : LivePreview.lowercasingSentenceStart(next))
    }

    /// Where to cut a long recording for its final transcription so each
    /// piece fits one model window (about 15 s): in the middle of the
    /// longest pause within reach, so no word is ever split. A stretch with
    /// no pause is left whole for the model to handle. Empty for recordings
    /// that fit in one piece.
    public static func finalCuts(
        levels: [LevelChunk], duration: Double, maxPiece: Double = 14
    ) -> [Double] {
        let threshold = speechThreshold(levels)
        let minimumPause = 0.3
        var cuts: [Double] = []
        var start = 0.0
        while duration - start > maxPiece {
            // Runs of quiet chunks whose middle falls in the reachable window.
            var best: (start: Double, end: Double)?
            var runStart: Double?
            var previousEnd = 0.0
            for chunk in levels {
                defer { previousEnd = chunk.end }
                guard chunk.end > start + maxPiece / 3 else { continue }
                if chunk.decibels < threshold {
                    if runStart == nil { runStart = previousEnd }
                } else if let open = runStart {
                    consider(open, previousEnd)
                    runStart = nil
                }
                if chunk.end > start + maxPiece { break }
            }
            if let open = runStart { consider(open, previousEnd) }

            func consider(_ runStart: Double, _ runEnd: Double) {
                let middle = (runStart + runEnd) / 2
                guard runEnd - runStart >= minimumPause, middle > start, middle <= start + maxPiece
                else { return }
                if best.map({ runEnd - runStart > $0.end - $0.start }) ?? true {
                    best = (runStart, runEnd)
                }
            }

            if let best {
                let cut = (best.start + best.end) / 2
                cuts.append(cut)
                start = cut
            } else {
                // No pause within reach: leave this stretch whole.
                start += maxPiece
            }
        }
        return cuts
    }

    /// Whether a recording has any speech in it at all. The speech model
    /// invents words ("Mm-hmm.") for a recording of room noise alone.
    /// Errs toward speech: a voice reaching -40 dB counts on its own (so a
    /// recording that is speech throughout is never mistaken for a quiet
    /// room), and so does anything well above the room's floor.
    public static func containsSpeech(_ levels: [LevelChunk]) -> Bool {
        guard !levels.isEmpty else { return false }
        let sorted = levels.map(\.decibels).sorted()
        let floor = sorted[sorted.count / 10]
        return levels.contains { $0.decibels >= -40 || ($0.decibels >= floor + 15 && $0.decibels >= -50) }
    }

    /// Loudness above which audio counts as speech: well above the quiet
    /// floor of this recording, within sane absolute bounds.
    static func speechThreshold(_ levels: [LevelChunk]) -> Float {
        guard !levels.isEmpty else { return -40 }
        let sorted = levels.map(\.decibels).sorted()
        let floor = sorted[sorted.count / 10]
        return min(max(floor + 12, -48), -30)
    }

    /// The end of the quietest chunk in a span, where a word break is most
    /// likely.
    static func quietestPoint(_ levels: [LevelChunk], from start: Double, to end: Double) -> Double? {
        levels.filter { $0.end > start && $0.end <= end }
            .min { $0.decibels < $1.decibels }?.end
    }

    /// RMS loudness of samples in dBFS.
    public static func decibels<C: Collection>(of samples: C) -> Float where C.Element == Float {
        guard !samples.isEmpty else { return -120 }
        var sumOfSquares: Float = 0
        for sample in samples { sumOfSquares += sample * sample }
        let rms = (sumOfSquares / Float(samples.count)).squareRoot()
        return max(20 * log10(max(rms, .leastNormalMagnitude)), -120)
    }
}
