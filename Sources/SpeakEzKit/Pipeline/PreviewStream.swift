import Foundation

/// Schedules overlapping transcriptions and appends confirmed words to the
/// live preview. The recording clock and the word times share the same
/// time base once a pass's start is added to each word.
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

    /// A transcription to run: the audio from `from` to `to`.
    public struct Pass: Equatable, Sendable {
        public var from: Double
        public var to: Double
        /// Whether the pass reaches past the end of the speech so far, so
        /// its last word was heard whole.
        public var hearsSpeechEnd: Bool = false
    }

    /// A word a pass heard, with its time in seconds from the pass start.
    public struct HeardWord: Equatable, Sendable {
        public var text: String
        public var start: Double
        public var end: Double

        public init(text: String, start: Double, end: Double) {
            self.text = text
            self.start = start
            self.end = end
        }

        fileprivate var key: String {
            text.lowercased().filter { $0.isLetter || $0.isNumber }
        }

        fileprivate var trailingPunctuation: String {
            String(text.reversed().prefix { PreviewStream.punctuation.contains($0) }.reversed())
        }
    }

    /// Only confirmed words enter the field. Keep the last one's position in
    /// the recording so the model can hear context again without retyping it.
    public private(set) var text = ""
    private var lastShown: HeardWord?
    private var shownCount = 0
    private var pending: [String] = []
    private var earlier: [String] = []
    private var windowStart = 0.0
    private var transcribedThrough = 0.0
    private var needsConfirmation = false
    private var reachedSpeechEnd = false

    static let minimumNewAudio = 0.25
    static let trailingAudio = 0.3
    static let pauseToReset = 2.0
    static let maximumWindow = 10.0
    static let contextDuration = 3.0

    public init() {}

    /// A short pause lets the last word settle, but keeps the preceding
    /// audio. Decoding each isolated word as a new sentence loses context
    /// ("to" becomes "Two.") and adds a period after every hesitation.
    public mutating func nextPass(levels: [LevelChunk], now: Double) -> Pass? {
        // Steady soft speech can be its own noise floor. Use the same
        // absolute speech cutoff as the full recording in that case.
        let threshold = min(Self.speechThreshold(levels), -40)
        guard let speech = levels.last(where: { $0.end > windowStart && $0.decibels >= threshold })
        else { return nil }

        let endpoint = speech.end + Self.trailingAudio
        if transcribedThrough >= endpoint, !needsConfirmation {
            if now >= speech.end + Self.pauseToReset {
                if pending.isEmpty, let lastShown { text += lastShown.trailingPunctuation }
                windowStart = transcribedThrough
                lastShown = nil
                shownCount = 0
                pending = []
                earlier = []
            }
            return nil
        }
        guard now - transcribedThrough >= Self.minimumNewAudio else { return nil }

        // Skip long stretches of silence before the next phrase, leaving
        // enough lead-in for the first quiet consonant.
        if transcribedThrough == windowStart,
            let first = levels.first(where: { $0.end > windowStart && $0.decibels >= threshold })
        {
            windowStart = max(windowStart, first.end - 0.6)
        }
        return Pass(from: windowStart, to: now, hearsSpeechEnd: now >= endpoint)
    }

    /// The recognizer can change an early word on every pass. Compare only
    /// words after the last one shown, so that disagreement cannot erase the
    /// text or block the rest of the sentence.
    public mutating func received(words: [HeardWord], for pass: Pass, fixCapitalization: Bool = true) {
        guard pass.from == windowStart, pass.to > transcribedThrough else { return }
        // Ignore completions timed inside the silence the decoder appends.
        let words = words.filter { $0.start < pass.to - pass.from && !$0.text.isEmpty }
        let offset = firstNewWord(in: words)
        let fresh = words.dropFirst(offset)
        let keys = fresh.map(\.key)
        var agreement = zip(keys, pending).prefix(while: ==).count
        // When one word alternates between two readings, accept the one
        // heard twice in three passes if the following word agrees too.
        // A single repeated guess at the edge is never enough.
        if agreement == 0, keys.count > 1 {
            let repeated = zip(keys, earlier).prefix(while: ==).count
            if repeated >= 2 { agreement = repeated }
        }
        // A decoder can complete the same half-spoken word twice. Wait for
        // another word or real quiet, even when the model adds a period.
        let complete = pass.hearsSpeechEnd ? fresh.count : max(0, fresh.count - 1)
        let count = min(agreement, complete)
        if count > 0 {
            var addition = fresh.prefix(count).map(\.text).joined(separator: " ")
            while let last = addition.last, Self.punctuation.contains(last) { addition.removeLast() }
            let before = offset > 0 ? words[offset - 1] : nil
            if let before, before.key == lastShown?.key {
                text += before.trailingPunctuation + " " + addition
            } else {
                text = Self.joined(text, addition, fixCapitalization: fixCapitalization)
            }
            shownCount = offset + count
            var last = words[shownCount - 1]
            last.start += pass.from
            last.end += pass.from
            lastShown = last
        }
        earlier = Array(pending.dropFirst(count))
        pending = Array(keys.dropFirst(count))
        // If the first pass after a pause introduced a new word, allow one
        // more look. Never flush a single guess (or loop on room noise).
        let firstQuietPass = pass.hearsSpeechEnd && !needsConfirmation
        needsConfirmation = firstQuietPass && (!pending.isEmpty || words.isEmpty)
        reachedSpeechEnd = pass.hearsSpeechEnd && pending.isEmpty && !words.isEmpty
        transcribedThrough = pass.to

        // Roll the audio window, retaining context on both sides of the
        // last shown word. Never split based on an unconfirmed guess.
        if pass.to - pass.from > Self.maximumWindow {
            if let lastShown, lastShown.end.isFinite {
                windowStart = max(windowStart, lastShown.start - Self.contextDuration)
            } else if lastShown == nil, words.isEmpty {
                // Background noise should not grow a window indefinitely.
                windowStart = pass.to - Self.contextDuration
            }
        }
    }

    /// With cleanup off, words already shown belong to the user. Only
    /// recognize the outstanding end, with the same context as the preview.
    public enum Completion: Equatable, Sendable {
        case fullRecording
        case complete(String)
        case tail(Pass)
    }

    public func rawCompletion(levels: [LevelChunk], duration: Double) -> Completion {
        guard !text.isEmpty else { return .fullRecording }
        let threshold = min(Self.speechThreshold(levels), -40)
        let resumed = levels.contains { $0.end > transcribedThrough && $0.decibels >= threshold }
        if reachedSpeechEnd && !resumed {
            return .complete(text + (lastShown?.trailingPunctuation ?? ""))
        }
        return .tail(Pass(from: windowStart, to: duration, hearsSpeechEnd: true))
    }

    /// Use timestamps to skip the audio already typed, even when the
    /// recognizer has changed its mind about an earlier word.
    public func appendingTail(_ heard: [HeardWord], for pass: Pass) -> String {
        guard pass.from == windowStart, pass.to >= transcribedThrough else { return text }
        let words = heard.filter { $0.start < pass.to - pass.from && !$0.text.isEmpty }
        let offset = firstNewWord(in: words)
        let suffix = words.dropFirst(offset).map(\.text).joined(separator: " ")
        let punctuation: String
        if offset > 0, words[offset - 1].key == lastShown?.key {
            punctuation = words[offset - 1].trailingPunctuation
        } else {
            punctuation = suffix.isEmpty ? lastShown?.trailingPunctuation ?? "" : ""
        }
        return text + punctuation + (suffix.isEmpty ? "" : " " + suffix)
    }

    /// Match the last visible word near its original time. Word endings
    /// include the decoder's artificial silence, so only starts are reliable.
    /// If it was reinterpreted, skip the same audio. Untimed results can
    /// only be aligned by position.
    private func firstNewWord(in words: [HeardWord]) -> Int {
        guard let lastShown else { return 0 }
        guard lastShown.end.isFinite, words.first?.end.isFinite == true else {
            return min(shownCount, words.count)
        }
        let start = lastShown.start - windowStart
        let key = lastShown.key
        // Parakeet reports time in 80 ms frames. Allow a few frames of
        // variation after rolling the window, preferring the closest match.
        let frame = 0.08
        func distance(_ index: Int) -> Double { abs(words[index].start - start) }
        let matches = words.indices.filter { distance($0) <= 4 * frame && words[$0].key == key }
        if let match = matches.min(by: { distance($0) < distance($1) }) {
            return match + 1
        }
        return words.prefix { $0.start <= start + frame }.count
    }

    private static let punctuation = ".,;:!?"

    /// Joins the transcript of a recording piece to the text before it,
    /// letting the piece's pass decide the punctuation at the seam.
    /// `heardBefore` is that pass's version of the last word before the cut
    /// (it heard some audio before its piece); when it is the same word as
    /// the end of `head`, its punctuation replaces the head's. That way one
    /// pass decides both sides of the seam ("case, since" rather than one
    /// pass's "case." meeting another's "since").
    public static func joiningPiece(
        _ piece: String, after head: String, heardBefore: String?, fixCapitalization: Bool = true
    )
        -> String
    {
        guard let heardBefore, !head.isEmpty, !piece.isEmpty else {
            return joined(head, piece, fixCapitalization: fixCapitalization)
        }
        let letters = { (word: Substring) in word.lowercased().filter { $0.isLetter || $0.isNumber } }
        let trailing = { (word: Substring) in
            String(word.reversed().prefix { ".,;:!?".contains($0) }.reversed())
        }
        let lastSpace =
            head.lastIndex(where: \.isWhitespace).map { head.index(after: $0) }
            ?? head.startIndex
        let headWord = head[lastSpace...]
        let contextWord = Substring(heardBefore)
        guard !letters(headWord).isEmpty, letters(headWord) == letters(contextWord) else {
            return joined(head, piece, fixCapitalization: fixCapitalization)
        }
        let bare = String(head.dropLast(trailing(headWord).count))
        let reconciled = bare + trailing(contextWord)
        // The piece's own first word already has the case its pass chose.
        return reconciled + " " + piece
    }

    /// Keep the recognizer's case across audio windows when cleanup is off.
    public static func joined(_ head: String, _ next: String, fixCapitalization: Bool = true) -> String {
        guard !head.isEmpty else { return next }
        guard !next.isEmpty else { return head }
        let endsSentence = head.last.map { ".?!".contains($0) } ?? false
        let body = fixCapitalization && !endsSentence ? LivePreview.lowercasingSentenceStart(next) : next
        return head + " " + body
    }

    /// Where to cut a long recording for its final transcription so each
    /// piece, with the context heard on both sides of it, fits one model
    /// window (about 15 s): in the middle of the
    /// longest pause within reach, so no word is ever split. A stretch with
    /// no pause is left whole for the model to handle. Empty for recordings
    /// that fit in one piece.
    public static func finalCuts(
        levels: [LevelChunk], duration: Double, maxPiece: Double = 9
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

    /// RMS loudness of samples in dBFS.
    public static func decibels<C: Collection>(of samples: C) -> Float where C.Element == Float {
        guard !samples.isEmpty else { return -120 }
        var sumOfSquares: Float = 0
        for sample in samples { sumOfSquares += sample * sample }
        let rms = (sumOfSquares / Float(samples.count)).squareRoot()
        return max(20 * log10(max(rms, .leastNormalMagnitude)), -120)
    }
}
