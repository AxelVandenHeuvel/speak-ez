import Testing
@testable import SpeakEzKit

@Suite struct RunOnSplitterTests {
    // The model dropped and changed joining words. Only the suggested
    // sentence boundaries should carry over to the original dictation.
    static let garden =
        "I want to reach out to a local garden club, but I don't know what to say, and I want to have something to stand out, like maybe a little herb garden that we could build together showing how to grow fresh herbs and I'm interested and I'm ready to learn new things in order to help out more with the spring planting, and currently I have to start the first batch of seedlings indoors because the greenhouse is still missing a few panels from the storm that came through our town last weekend so I need a sunny windowsill for now."
    static let gardenModel = [
        "I want to reach out to a local garden club.", "but I don't know what to say.",
        "I want to have something to stand out.",
        "like maybe a little herb garden that we could build together.",
        "showing how to grow fresh herbs.", "I'm interested.",
        "I'm ready to learn new things.", "in order to help out more with the spring planting.",
        "and currently I have to start the first batch of seedlings indoors.",
        "because the greenhouse is still missing a few panels from the storm that came through our town last weekend.",
        "so I need a sunny windowsill for now.",
    ]

    @Test func aRunOnSentenceIsSplitWhereThoughtsBegin() {
        let result = RunOnSplitter.split(Self.garden, at: Self.gardenModel)
        #expect(result == "I want to reach out to a local garden club, but I don't know what to say. I want to have something to stand out, like maybe a little herb garden that we could build together showing how to grow fresh herbs and I'm interested. I'm ready to learn new things in order to help out more with the spring planting. Currently I have to start the first batch of seedlings indoors because the greenhouse is still missing a few panels from the storm that came through our town last weekend. So I need a sunny windowsill for now.")
    }

    @Test func onlyPunctuationCapitalizationAndAJoiningAndChange() throws {
        let result = RunOnSplitter.split(Self.garden, at: Self.gardenModel)
        var before = AIOutputGuard.words(in: Self.garden)
        let after = AIOutputGuard.words(in: result)
        // The only words allowed to go are leading "and"s.
        for word in after {
            let index = try #require(before.firstIndex(of: word))
            #expect(before[..<index].allSatisfy { $0 == "and" })
            before.removeSubrange(...index)
        }
        #expect(before.allSatisfy { $0 == "and" })
    }

    @Test func everyPieceIsLongEnoughToStandAlone() {
        // The model splitting off every clause must not produce fragments.
        let sentence = "So I think we should ship it on Monday and then we can see how it goes and if the numbers look bad we can roll it back and I'll write up a summary for the team on Tuesday so everyone knows what happened and what to watch out for next time."
        let model = [
            "So I think we should ship it on Monday.", "And then we can see how it goes.",
            "But if the numbers look bad we can roll it back.",
            "And I'll write up a summary for the team on Tuesday.",
            "So everyone knows what happened and what to watch out for next time.",
        ]
        let result = RunOnSplitter.split(sentence, at: model)
        #expect(result == "So I think we should ship it on Monday and then we can see how it goes and if the numbers look bad we can roll it back. I'll write up a summary for the team on Tuesday so everyone knows what happened and what to watch out for next time.")
    }

    @Test func modelSentencesThatDoNotMatchChangeNothing() {
        let sentence = Self.garden
        #expect(RunOnSplitter.split(sentence, at: ["Something else entirely.", "Paris."]) == sentence)
        #expect(RunOnSplitter.split(sentence, at: [sentence]) == sentence)
    }

    @Test func onlyLongSentencesAreCandidates() {
        let text = "Short one. " + Self.garden + " Another short one."
        let ranges = RunOnSplitter.longSentences(in: text)
        #expect(ranges.count == 1)
        #expect(ranges.map { String(text[$0]) } == [Self.garden])
        let applied = RunOnSplitter.applying(
            ranges.map { ($0, Self.gardenModel) }, to: text)
        #expect(applied.hasPrefix("Short one. I want to reach out"))
        #expect(applied.hasSuffix("So I need a sunny windowsill for now. Another short one."))
    }

    @Test func neverBreaksAfterAWordThatNeedsMore() {
        // Seen live: "stand out, like. Maybe a little" and "which. I guess".
        let sentence = "I want to reach out to a local garden club, but I don't know what to say, and I want to have something to stand out, like maybe a little herb garden that we could build together showing how to grow fresh herbs and I'm interested."
        let model = [
            "I want to reach out to a local garden club, but I don't know what to say, and I want to have something to stand out, like.",
            "Maybe a little herb garden that we could build together showing how to grow fresh herbs and I'm interested.",
        ]
        #expect(RunOnSplitter.split(sentence, at: model) == sentence)
    }
}
