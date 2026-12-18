import Testing

@testable import SpeakEzKit

struct RawDictationTests {
    typealias Word = PreviewStream.HeardWord

    private func confirmed(_ words: [Word], quiet: Bool) -> PreviewStream {
        var stream = PreviewStream()
        for time in [1.5, 2.0] {
            stream.received(
                words: words, for: .init(from: 0, to: time, hearsSpeechEnd: quiet),
                fixCapitalization: false)
        }
        return stream
    }

    private let words = [
        Word(text: "See", start: 0.1, end: 0.3),
        Word(text: "Alice", start: 0.4, end: 0.7),
        Word(text: "tomorrow.", start: 0.8, end: 1.3),
    ]

    @Test func noPreviewUsesTheWholeRecording() {
        var stream = PreviewStream()
        #expect(stream.rawCompletion(levels: [], duration: 0.4) == .fullRecording)
        stream.received(words: words, for: .init(from: 0, to: 1.6))
        #expect(stream.rawCompletion(levels: [], duration: 1.8) == .fullRecording)
    }

    @Test func settledWordsNeedNoFurtherRecognitionEvenAfterAPause() {
        var stream = confirmed(words, quiet: true)
        let levels = [
            PreviewStream.LevelChunk(end: 1.4, decibels: -20),
            .init(end: 2.3, decibels: -70),
        ]
        #expect(stream.text == "See Alice tomorrow")
        let done = PreviewStream.Completion.complete("See Alice tomorrow.")
        #expect(stream.rawCompletion(levels: levels, duration: 2.3) == done)
        #expect(stream.nextPass(levels: levels, now: 4) == nil)
        #expect(stream.text == "See Alice tomorrow.")
        #expect(stream.rawCompletion(levels: levels, duration: 4.3) == done)
    }

    @Test func releasingWhileSpeakingNeverRewritesConfirmedWords() {
        let stream = confirmed(words, quiet: false)
        #expect(stream.text == "See Alice")
        guard case .tail(let pass) = stream.rawCompletion(levels: [], duration: 2.25) else {
            Issue.record("Expected a final pass for the unfinished word")
            return
        }
        let changed = [
            Word(text: "C.", start: 0, end: 0.2),
            Word(text: "Allis", start: 0.4, end: 0.7), words[2],
            Word(text: "phantom", start: 2.3, end: 3),
        ]
        let text = stream.appendingTail(changed, for: pass)
        #expect(text == "See Alice tomorrow.")
        #expect(LiveTyping.edit(from: stream.text, to: text) == .init(deleteCount: 0, insert: " tomorrow."))
        #expect(stream.appendingTail([], for: pass) == stream.text)
    }

    @Test func speechInTheReleaseGraceIsIncludedExactlyOnce() {
        let stream = confirmed(words, quiet: true)
        let levels = [PreviewStream.LevelChunk(end: 2.15, decibels: -19)]
        guard case .tail(let pass) = stream.rawCompletion(levels: levels, duration: 2.25) else {
            Issue.record("Expected a new word while releasing the key")
            return
        }
        let final = [
            words[0], words[1],
            Word(text: "tomorrow", start: 0.8, end: 1.3),
            Word(text: "morning.", start: 2.05, end: 2.2),
        ]
        #expect(stream.appendingTail(final, for: pass) == "See Alice tomorrow morning.")
    }

    @Test func aRolledWindowHonorsRepeatedWordsAndTheAbsoluteTime() {
        var stream = PreviewStream()
        let phrase = [
            Word(text: "the", start: 10.1, end: 10.4),
            Word(text: "the", start: 10.4, end: 10.6),
            Word(text: "build.", start: 10.7, end: 11),
        ]
        for time in [11.0, 11.3] {
            stream.received(words: phrase, for: .init(from: 0, to: time), fixCapitalization: false)
        }
        #expect(stream.text == "the the")
        guard case .tail(let pass) = stream.rawCompletion(levels: [], duration: 11.5) else {
            Issue.record("Expected a final audio window")
            return
        }
        #expect(pass.from > 7)
        let tail = phrase.map { Word(text: $0.text, start: $0.start - pass.from, end: $0.end - pass.from) }
        #expect(stream.appendingTail(tail, for: pass) == "the the build.")
    }

    @Test func rawFinishNeverDeletesExistingText() {
        func finish(_ final: String) -> LiveTyping.FinalAction {
            LiveTyping.finalAction(
                context: "Hi,", keptContext: "Hi,", final: final, sentEdit: true,
                fieldIntact: true, fixCapitalization: false, appendOnlyFrom: "Hi, Alice")
        }
        #expect(finish("Alyce.") == .leaveAlone)
        #expect(finish("") == .leaveAlone)
        #expect(finish("Alice.") == .revise("Hi, Alice."))
    }
}
