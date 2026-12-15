import Testing
@testable import SpeakEzKit

@Suite struct PreviewStreamTests {
    /// Loudness chunks every 0.1 s: speech (-20 dB) inside the given spans,
    /// room noise (-60 dB) elsewhere.
    private func levels(until end: Double, speech: [ClosedRange<Double>]) -> [PreviewStream.LevelChunk] {
        stride(from: 0.1, through: end + 0.0001, by: 0.1).map { time in
            let talking = speech.contains { $0.contains(time) }
            return PreviewStream.LevelChunk(end: time, decibels: talking ? -20 : -60)
        }
    }

    @Test func silenceAloneTranscribesNothing() {
        var stream = PreviewStream()
        for now in stride(from: 0.5, through: 10, by: 0.15) {
            #expect(stream.nextPass(levels: levels(until: now, speech: []), now: now) == nil)
        }
        #expect(stream.text.isEmpty)
    }

    @Test func speechIsTranscribedFromTheLastCommit() throws {
        var stream = PreviewStream()
        let passPlanned = stream.nextPass(levels: levels(until: 1, speech: [0.2...1]), now: 1)
        let pass = try #require(passPlanned)
        #expect(pass == PreviewStream.Pass(from: 0, to: 1, commits: false))
        stream.received("Hello there", for: pass)
        #expect(stream.text == "Hello there")
    }

    @Test func textStaysPutDuringSilence() throws {
        var stream = PreviewStream()
        let speech = [0.2...1.5]
        let passPlanned = stream.nextPass(levels: levels(until: 2, speech: speech), now: 2)
        let pass = try #require(passPlanned)
        stream.received("Hello there.", for: pass)
        // Holding the key in silence: no more passes, the text never changes.
        for now in stride(from: 2.15, through: 20, by: 0.15) {
            #expect(stream.nextPass(levels: levels(until: now, speech: speech), now: now) == nil)
            #expect(stream.text == "Hello there.")
        }
        #expect(stream.committed == "Hello there.")
    }

    @Test func aPauseCommitsSoLaterSpeechOnlyRetranscribesTheTail() throws {
        var stream = PreviewStream()
        var speech = [0.2...1.5]
        let firstPlanned = stream.nextPass(levels: levels(until: 2, speech: speech), now: 2)
        let first = try #require(firstPlanned)
        stream.received("Hello there", for: first)
        #expect(stream.nextPass(levels: levels(until: 2.3, speech: speech), now: 2.3) == nil)
        #expect(stream.committed == "Hello there")

        speech.append(3...4)
        let secondPlanned = stream.nextPass(levels: levels(until: 4, speech: speech), now: 4)
        let second = try #require(secondPlanned)
        #expect(second.from == stream.committedEnd)
        #expect(second.from >= 1.8 && second.from < 3)
        stream.received("And then we ship", for: second)
        // Continues the unfinished sentence: no fresh capital.
        #expect(stream.text == "Hello there and then we ship")
    }

    @Test func aFinishedSentenceKeepsTheNextCapital() throws {
        var stream = PreviewStream()
        var speech = [0.2...1.5]
        let firstPlanned = stream.nextPass(levels: levels(until: 2, speech: speech), now: 2)
        let first = try #require(firstPlanned)
        stream.received("Hello there.", for: first)
        _ = stream.nextPass(levels: levels(until: 2.3, speech: speech), now: 2.3)
        speech.append(3...4)
        let secondPlanned = stream.nextPass(levels: levels(until: 4, speech: speech), now: 4)
        let second = try #require(secondPlanned)
        stream.received("Then we ship", for: second)
        #expect(stream.text == "Hello there. Then we ship")
    }

    @Test func theEndOfSpeechIsAlwaysHeardBeforeCommitting() throws {
        var stream = PreviewStream()
        let speech = [0.2...1.5]
        // A pass that ran while still talking...
        let earlyPlanned = stream.nextPass(levels: levels(until: 1.2, speech: speech), now: 1.2)
        let early = try #require(earlyPlanned)
        stream.received("Hello", for: early)
        // ...is followed by one that hears the last word, not by a commit.
        let lastPlanned = stream.nextPass(levels: levels(until: 2.5, speech: speech), now: 2.5)
        let last = try #require(lastPlanned)
        #expect(last.to == 2.5)
        stream.received("Hello there", for: last)
        _ = stream.nextPass(levels: levels(until: 2.7, speech: speech), now: 2.7)
        #expect(stream.committed == "Hello there")
    }

    @Test func passesAreSpacedOut() throws {
        var stream = PreviewStream()
        let speech = [0.2...10.0]
        let passPlanned = stream.nextPass(levels: levels(until: 1, speech: speech), now: 1)
        let pass = try #require(passPlanned)
        stream.received("one", for: pass)
        #expect(stream.nextPass(levels: levels(until: 1.2, speech: speech), now: 1.2) == nil)
        #expect(stream.nextPass(levels: levels(until: 1.4, speech: speech), now: 1.4) != nil)
    }

    @Test func longSpeechWithoutPausesCommitsAtItsQuietestPoint() throws {
        var stream = PreviewStream()
        // Talking nonstop for 14 s with one softer moment at 8 s.
        var chunks = levels(until: 14, speech: [0.1...14])
        let soft = try #require(chunks.firstIndex { abs($0.end - 8) < 0.01 })
        chunks[soft].decibels = -35
        let passPlanned = stream.nextPass(levels: chunks, now: 14)
        let pass = try #require(passPlanned)
        #expect(pass.commits)
        #expect(abs(pass.to - 8) < 0.01)
        stream.received("A long first part", for: pass)
        #expect(stream.committed == "A long first part")
        let nextPlanned = stream.nextPass(levels: chunks, now: 14)
        let next = try #require(nextPlanned)
        #expect(next == PreviewStream.Pass(from: pass.to, to: 14, commits: false))
    }

    @Test func staleResultsAreIgnored() throws {
        var stream = PreviewStream()
        let speech = [0.2...1.5]
        let passPlanned = stream.nextPass(levels: levels(until: 2, speech: speech), now: 2)
        let pass = try #require(passPlanned)
        stream.received("Hello there", for: pass)
        _ = stream.nextPass(levels: levels(until: 2.3, speech: speech), now: 2.3)
        // A result for the pre-commit tail arrives late.
        stream.received("Something else", for: pass)
        #expect(stream.text == "Hello there")
    }

    @Test func speechThresholdAdaptsToTheRoom() {
        let quiet = (0..<20).map { PreviewStream.LevelChunk(end: Double($0), decibels: -70) }
        #expect(PreviewStream.speechThreshold(quiet) == -48)
        let noisy = (0..<20).map { PreviewStream.LevelChunk(end: Double($0), decibels: -50) }
        #expect(PreviewStream.speechThreshold(noisy) == -38)
        let loud = (0..<20).map { PreviewStream.LevelChunk(end: Double($0), decibels: -30) }
        #expect(PreviewStream.speechThreshold(loud) == -30)
    }

    @Test func decibelsOfSamples() {
        #expect(PreviewStream.decibels(of: [Float]()) == -120)
        #expect(PreviewStream.decibels(of: [Float](repeating: 0, count: 10)) == -120)
        #expect(abs(PreviewStream.decibels(of: [Float](repeating: 0.1, count: 10)) + 20) < 0.01)
    }

    @Test func roomNoiseAloneIsNotSpeech() {
        #expect(!PreviewStream.containsSpeech(levels(until: 6, speech: [])))
        #expect(PreviewStream.containsSpeech(levels(until: 6, speech: [2...2.5])))
        #expect(!PreviewStream.containsSpeech([]))
        // Speaking the whole time, softly: still speech.
        let steady = (1...20).map { PreviewStream.LevelChunk(end: Double($0) / 10, decibels: -38) }
        #expect(PreviewStream.containsSpeech(steady))
    }

    @Test func shortRecordingsAreNotCut() {
        #expect(PreviewStream.finalCuts(levels: levels(until: 10, speech: [0.1...9.5]), duration: 10).isEmpty)
    }

    @Test func longRecordingsAreCutInTheirLongestPauses() throws {
        // Speech with a short pause at 5 s and a long one at 9-10 s, then
        // more speech to 20 s.
        let speech = [0.1...4.9, 5.3...8.9, 10.1...20.0]
        let cuts = PreviewStream.finalCuts(levels: levels(until: 20, speech: speech), duration: 20)
        #expect(cuts.count == 1)
        let cut = try #require(cuts.first)
        #expect(cut > 9 && cut < 10.1)
    }

    @Test func everyPieceFitsWhenPausesAllow() {
        // Three minutes of sentences, each 6 s of speech and a 0.8 s pause.
        var speech: [ClosedRange<Double>] = []
        var time = 0.1
        while time < 180 {
            speech.append(time...(time + 6))
            time += 6.8
        }
        let cuts = PreviewStream.finalCuts(levels: levels(until: 180, speech: speech), duration: 180)
        let bounds = [0] + cuts + [180]
        for (from, to) in zip(bounds, bounds.dropFirst()) {
            #expect(to - from <= 14.01)
        }
        // Every cut is inside a pause, never in speech.
        for cut in cuts {
            #expect(!speech.contains { $0.contains(cut) })
        }
    }

    @Test func nonstopSpeechIsNeverCutMidWord() {
        let cuts = PreviewStream.finalCuts(levels: levels(until: 30, speech: [0.1...30]), duration: 30)
        #expect(cuts.isEmpty)
    }
}
