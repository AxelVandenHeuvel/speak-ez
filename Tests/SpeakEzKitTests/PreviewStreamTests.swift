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

    private func pass(_ time: Double, quiet: Bool = false, start: Double = 0) -> PreviewStream.Pass {
        PreviewStream.Pass(from: start, to: time, hearsSpeechEnd: quiet)
    }

    private func words(_ text: String) -> [PreviewStream.HeardWord] {
        text.split(separator: " ").map { .init(text: String($0), start: 0, end: .infinity) }
    }

    private func next(_ stream: inout PreviewStream, at time: Double, speech: [ClosedRange<Double>])
        throws -> PreviewStream.Pass
    {
        let planned = stream.nextPass(levels: levels(until: time, speech: speech), now: time)
        return try #require(planned)
    }

    @Test func softSpeechThroughoutIsNotMistakenForTheNoiseFloor() {
        let levels = (1...10).map { PreviewStream.LevelChunk(end: Double($0) / 10, decibels: -38) }
        var stream = PreviewStream()
        #expect(stream.nextPass(levels: levels, now: 1) == pass(1))
    }

    @Test func passesAreSpacedOutAndStaleResultsCannotConfirmAGuess() throws {
        var stream = PreviewStream()
        let speech = [0.2...10.0]
        let first = try next(&stream, at: 1, speech: speech)
        #expect(first == pass(1))
        stream.received(words: words("Hello there"), for: first)
        stream.received(words: words("Hello there"), for: first)
        #expect(stream.text.isEmpty)
        #expect(stream.nextPass(levels: levels(until: 1.2, speech: speech), now: 1.2) == nil)
        let second = try next(&stream, at: 1.4, speech: speech)
        stream.received(words: words("Hello there friend"), for: second)
        stream.received(words: words("Something else"), for: first)
        #expect(stream.text == "Hello there")
    }

    @Test func aPauseConfirmsTheLastWordAndThenStopsTranscribing() throws {
        var stream = PreviewStream()
        let speech = [0.2...1.5]
        let early = try next(&stream, at: 1.2, speech: speech)
        stream.received(words: words("Hello"), for: early)
        let first = try next(&stream, at: 1.9, speech: speech)
        #expect(first.hearsSpeechEnd)
        stream.received(words: words("Hello there."), for: first)
        #expect(stream.text == "Hello")
        let second = try next(&stream, at: 2.2, speech: speech)
        stream.received(words: words("Hello there."), for: second)
        #expect(stream.text == "Hello there")
        for now in stride(from: 2.4, through: 20, by: 0.2) {
            #expect(stream.nextPass(levels: levels(until: now, speech: speech), now: now) == nil)
        }
        #expect(stream.text == "Hello there.")
    }

    @Test func aShortPauseKeepsContextForSlowSpeech() throws {
        var stream = PreviewStream()
        let speech = [0.1...0.5, 1.5...1.9, 3.2...3.6, 4.6...5.0]
        for (time, heard, shown) in [
            (0.4, "Please.", ""), (0.8, "Please.", "Please"),
            (1.6, "Please say.", "Please"), (2.0, "Please send.", "Please"),
            (2.3, "Please send.", "Please send"),
            (3.4, "Please send the", "Please send"),
            (3.9, "Please send the", "Please send the"),
            (4.8, "Please send the new", "Please send the"),
            (5.4, "Please send the new", "Please send the new"),
        ] {
            let planned = try next(&stream, at: time, speech: speech)
            #expect(planned.from == 0)
            stream.received(words: words(heard), for: planned)
            #expect(stream.text == shown)
        }
    }

    @Test(arguments: [true, false])
    func longSilencesSkipQuietAudioAndNeverCommitARawGuess(fixCapitalization: Bool) throws {
        var stream = PreviewStream()
        let speech = [0.2...1.5, 40.1...41.0]
        stream.received(words: words("Hello there"), for: pass(1))
        stream.received(words: words("Hello there friend"), for: pass(1.4))
        let first = try next(&stream, at: 1.9, speech: speech)
        stream.received(words: words("Hello the wrong."), for: first)
        let again = try next(&stream, at: 2.2, speech: speech)
        stream.received(words: [], for: again)
        #expect(stream.nextPass(levels: levels(until: 39, speech: speech), now: 39) == nil)
        #expect(stream.text == "Hello there")
        let resumed = try next(&stream, at: 40.6, speech: speech)
        #expect(resumed.from > 39 && resumed.from < 40.1)
        stream.received(words: words("And then we ship"), for: resumed, fixCapitalization: fixCapitalization)
        stream.received(words: words("Stale result"), for: again)
        let last = try next(&stream, at: 41.4, speech: speech)
        stream.received(words: words("And then we ship"), for: last, fixCapitalization: fixCapitalization)
        let expected = fixCapitalization ? "Hello there and then we ship" : "Hello there And then we ship"
        #expect(stream.text == expected)
    }

    @Test func aFinishedSentenceKeepsTheNextCapital() throws {
        var stream = PreviewStream()
        let speech = [0.2...1.5, 5...6]
        stream.received(words: words("Hello there"), for: pass(1))
        stream.received(words: words("Hello there."), for: pass(2, quiet: true))
        _ = stream.nextPass(levels: levels(until: 4, speech: speech), now: 4)
        let second = try next(&stream, at: 5.7, speech: speech)
        stream.received(words: words("Then we ship"), for: second)
        let last = try next(&stream, at: 6.4, speech: speech)
        stream.received(words: words("Then we ship"), for: last)
        #expect(stream.text == "Hello there. Then we ship")
    }

    @Test func longSpeechRetainsContextAndDoesNotRepeatOverlappingWords() throws {
        var stream = PreviewStream()
        let speech = [0.1...60.0]
        for i in 1...120 {
            let now = Double(i) / 2
            let planned = try next(&stream, at: now, speech: speech)
            #expect(now - planned.from <= PreviewStream.maximumWindow + 0.5)
            var heard: [PreviewStream.HeardWord] = []
            if planned.from > 0 { heard.append(.init(text: "fragment", start: 0, end: 0.1)) }
            for j in 0..<i {
                let start = Double(j) * 0.5 - planned.from
                if start < 0 { continue }
                heard.append(.init(text: "w\(j)", start: start, end: start + 0.4))
            }
            stream.received(words: heard, for: planned)
            #expect(stream.text == (0..<(i - 1)).map { "w\($0)" }.joined(separator: " "))
        }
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
        let cuts = PreviewStream.finalCuts(
            levels: levels(until: 20, speech: speech), duration: 20, maxPiece: 14)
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
            #expect(to - from <= 9.01)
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

    // MARK: - Stable words

    @Test func halfHeardWordsAreNeverShown() {
        var stream = PreviewStream()
        var history: [String] = []
        for (i, heard) in [
            "Hey T.", "Hey team.", "Hey team, quicker.", "Hey team, quick update on",
            "Hey team, quick update on the law.", "Hey team, quick update on the law.",
            "Hey team, quick update on the launch.",
        ].enumerated() {
            stream.received(words: words(heard), for: pass(Double(i + 1)))
            history.append(stream.text)
        }
        #expect(
            history == [
                "", "Hey", "Hey team", "Hey team", "Hey team, quick update on",
                "Hey team, quick update on the", "Hey team, quick update on the",
            ])
    }

    @Test func aPauseCannotRewriteOrTruncateWhatWasShown() {
        var stream = PreviewStream()
        stream.received(words: words("The new build is ready"), for: pass(1))
        stream.received(words: words("The new build is ready now"), for: pass(2))
        for (index, heard) in ["The new building.", "", "A different guess."].enumerated() {
            stream.received(words: words(heard), for: pass(Double(index + 3), quiet: true))
            #expect(stream.text == "The new build is ready")
        }
    }

    @Test func disagreementAboutShownWordsDoesNotBlockConfirmedNewOnes() {
        var stream = PreviewStream()
        for (index, heard) in [
            "a bit of Critics", "a bit of Critics 205", "a bit of Critt's 205 grade",
            "a bit of Crittx 205 grade zero", "a bit of Critt's 205 grade zero into",
            "a bit of Critics 205 grade Zero into the",
        ].enumerated() {
            stream.received(words: words(heard), for: pass(Double(index + 1)))
        }
        #expect(stream.text == "a bit of Critics 205 grade zero into")
    }

    @Test func anAlternatingNewWordDoesNotBlockTheRestOfTheSentence() {
        var stream = PreviewStream()
        for (i, heard) in [
            "Send the new", "Send a new report", "Send the new report to",
            "Send a new report to me", "Send the new report to me now",
        ].enumerated() {
            stream.received(words: words(heard), for: pass(Double(i + 1)))
        }
        #expect(stream.text == "Send the new report to me")
    }

    @Test func anIsolatedGuessDuringSilenceIsNeverTyped() throws {
        var stream = PreviewStream()
        let speech = [0.1...0.5]
        let first = try next(&stream, at: 0.9, speech: speech)
        stream.received(words: words("Yeah."), for: first)
        #expect(stream.text.isEmpty)
        let second = try next(&stream, at: 1.2, speech: speech)
        stream.received(words: [], for: second)
        #expect(stream.nextPass(levels: levels(until: 5, speech: speech), now: 5) == nil)
        #expect(stream.text.isEmpty)
    }

    @Test func anEarlierInsertionDoesNotShiftTheVisibleBoundary() {
        var stream = PreviewStream()
        let first = PreviewStream.HeardWord(text: "Report", start: 0, end: 0.4)
        let to = PreviewStream.HeardWord(text: "to", start: 0.5, end: 0.7)
        let me = PreviewStream.HeardWord(text: "me", start: 0.8, end: 1.0)
        let extra = PreviewStream.HeardWord(text: "it", start: 0.3, end: 0.4)
        stream.received(words: [first, to], for: pass(0.75))
        stream.received(words: [first, to, me], for: pass(1.1))
        stream.received(words: [first, extra, to, me], for: pass(1.5, quiet: true))
        #expect(stream.text == "Report to me")
    }

    @Test func punctuationWaitsUntilTheNextWordAndNeverFlipsAfterward() {
        var stream = PreviewStream()
        stream.received(words: words("Quick update on the launch."), for: pass(1))
        stream.received(words: words("Quick update on the launch. The"), for: pass(2))
        #expect(stream.text == "Quick update on the launch")
        stream.received(words: words("Quick update on the launch. The new"), for: pass(3))
        #expect(stream.text == "Quick update on the launch. The")
        stream.received(words: words("Quick update on the launch, the new build"), for: pass(4))
        #expect(stream.text == "Quick update on the launch. The new")
    }

    // MARK: - Seams between final pieces

    @Test func rawTranscriptionPreservesCaseAcrossAudioWindows() {
        #expect(PreviewStream.joined("Call", "Alice", fixCapitalization: false) == "Call Alice")
        #expect(
            PreviewStream.joiningPiece(
                "Alice.", after: "Call", heardBefore: "called", fixCapitalization: false) == "Call Alice.")
        #expect(PreviewStream.joined("Call", "Again") == "Call again")
    }

    @Test func theLaterPassDecidesSeamPunctuation() {
        // One pass ended its piece "case." while the next, which heard that
        // word too, wrote "case, since": the next pass decides both sides.
        #expect(
            PreviewStream.joiningPiece(
                "since it's tray mounted.", after: "Separate it from the case.", heardBefore: "case,")
                == "Separate it from the case, since it's tray mounted.")
        #expect(
            PreviewStream.joiningPiece(
                "Then I lube it.", after: "Tape the PCB", heardBefore: "PCB.")
                == "Tape the PCB. Then I lube it.")
    }

    @Test func aDifferentWordBeforeTheCutChangesNothing() {
        // The passes heard the last word differently: keep the plain join.
        #expect(
            PreviewStream.joiningPiece(
                "that I want", after: "the keyboard mods.", heardBefore: "nods,")
                == "the keyboard mods. that I want")
        #expect(PreviewStream.joiningPiece("Hello.", after: "", heardBefore: "x") == "Hello.")
    }
}
