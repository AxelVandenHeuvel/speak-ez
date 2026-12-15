import Foundation
import Testing
@testable import SpeakEzKit

@Suite struct SpokenCorrectionsTests {
    private func refine(_ text: String, options: RefinementOptions = .all) -> String {
        RulesRefiner(options: options).refineSync(text)
    }

    // MARK: - Roadmap examples

    @Test func inlineReplacementOfANumber() {
        #expect(refine("meet at five, no wait, six") == "Meet at six")
        #expect(refine("Meet at five, no wait, six.") == "Meet at six.")
    }

    @Test func scratchThatDropsThePreviousSentence() {
        #expect(refine("send it Monday. Scratch that. Send it Tuesday.") == "Send it Tuesday.")
    }

    @Test func deleteThatLastSentenceWithLeadIn() {
        #expect(
            refine("I think we should ship. Actually delete that last sentence. Let's wait.")
                == "Let's wait.")
    }

    // MARK: - Explicit commands

    @Test func commandOnlyTakesBackTheSentenceBeforeIt() {
        #expect(
            refine("Hi team. The build is red. Scratch that. The build is green.")
                == "Hi team. The build is green.")
    }

    @Test func commandAtTheEndLeavesTheRest() {
        #expect(refine("Hi team. The build is red. Scratch that.") == "Hi team.")
    }

    @Test func commandMidSentenceTakesBackTheSentenceSoFar() {
        #expect(refine("Hi. Meet at the cafe, scratch that, meet at the office.")
            == "Hi. Meet at the office.")
    }

    @Test func leadInsGoWithTheCommand() {
        #expect(refine("Send it Monday. No, scratch that. Send it Tuesday.")
            == "Send it Tuesday.")
        #expect(refine("Send it Monday. Oops, delete that. Send it Tuesday.")
            == "Send it Tuesday.")
    }

    @Test func leadInThatIsPartOfTheSentenceIsTakenBackToo() {
        #expect(refine("I said no, scratch that, I said yes.") == "I said yes.")
    }

    @Test func deleteTheLastSentenceVariants() {
        for command in ["Delete the last sentence.", "Delete last sentence.", "Scratch the last sentence."] {
            #expect(refine("Ship it. Wait a day. \(command) Ship tomorrow.") == "Ship it. Ship tomorrow.")
        }
    }

    @Test func deleteTheLastWord() {
        #expect(refine("Send it to Bob, delete the last word, Alice.") == "Send it to Alice.")
        #expect(refine("Send it to Bob Smith. Delete the last word.") == "Send it to Bob.")
    }

    @Test func deleteTheLastFewWords() {
        #expect(refine("Ship it right now, delete the last two words, today.") == "Ship it today.")
        #expect(refine("Ship it right now, delete the last 2 words, today.") == "Ship it today.")
    }

    @Test func everythingTakenBackLeavesNothing() {
        #expect(refine("Never mind this. Scratch that.") == "")
    }

    @Test func multipleCommandsApplyInOrder() {
        #expect(refine("One. Scratch that. Two. Scratch that. Three.") == "Three.")
    }

    // MARK: - Inline replacements

    @Test func replacesLikeForLikeValues() {
        #expect(refine("Ship on Monday, I mean Tuesday.") == "Ship on Tuesday.")
        #expect(refine("We need five, actually, six chairs.") == "We need six chairs.")
        #expect(refine("Meet at five, sorry, at six.") == "Meet at six.")
        #expect(refine("It starts at five o'clock, no, six o'clock.") == "It starts at six o'clock.")
        #expect(refine("Book it for June, or rather July.") == "Book it for July.")
        #expect(refine("Take the 3rd, wait no, the 4th exit.") == "Take the 4th exit.")
        #expect(refine("Do it today, no wait, tomorrow.") == "Do it tomorrow.")
    }

    @Test func chainedReplacements() {
        #expect(refine("I counted five, no, six, no, seven.") == "I counted seven.")
    }

    // MARK: - Ordinary prose stays

    @Test func leavesProseAlone() {
        let prose = [
            "There was no wait at the clinic.",
            "The cat will scratch that.",
            "Please scratch that itch for me.",
            "Can you delete that file?",
            "I'll delete that later.",
            "I mean it, this is important.",
            "Actually, I think five is fine.",
            "Sorry, I'm late.",
            "No, wait for me.",
            "I want the red one, no, the blue one.",
            "I have two dogs, actually three cats.",
            "We have five, no, that's too many.",
            "Wait, no, that's wrong.",
            "Is it five? No, six.",
            "We could do Monday, Tuesday, or Wednesday.",
            "Delete that.",
            "Scratch that, it was a typo.",
        ]
        for text in prose {
            #expect(refine(text) == text)
        }
    }

    @Test func commandWithNothingBeforeItIsKept() {
        // Corrections only reach back within one recording.
        #expect(refine("Scratch that.") == "Scratch that.")
        #expect(refine("Delete the last word.") == "Delete the last word.")
    }

    @Test func commandMustStandOnItsOwn() {
        // Followed by a word: part of a sentence, not a command.
        #expect(refine("I hate this. Scratch that off the list.")
            == "I hate this. Scratch that off the list.")
    }

    @Test func toggleOffKeepsEverything() {
        var options = RefinementOptions.all
        options.applySpokenCorrections = false
        let text = "Send it Monday. Scratch that. Send it Tuesday."
        #expect(refine(text, options: options) == text)
        #expect(refine("Meet at five, no wait, six.", options: options)
            == "Meet at five, no wait, six.")
    }

    // MARK: - Options persistence

    @Test func optionsSavedBeforeTheToggleExistedKeepTheirValues() throws {
        let legacy = #"{"removeFillers":false,"collapseStutters":true,"applyVocabulary":true,"fixCapitalization":false}"#
        let options = try JSONDecoder().decode(RefinementOptions.self, from: Data(legacy.utf8))
        #expect(options.removeFillers == false)
        #expect(options.fixCapitalization == false)
        #expect(options.applySpokenCorrections == true)
    }

    @Test func optionsRoundTrip() throws {
        var options = RefinementOptions.all
        options.applySpokenCorrections = false
        let data = try JSONEncoder().encode(options)
        #expect(try JSONDecoder().decode(RefinementOptions.self, from: data) == options)
    }

    // MARK: - Correctable spans

    @Test func spansCoverWhatACueCanTakeBack() {
        #expect(SpokenCorrections.correctableSpans(in: "Meet at five, no wait, let's do six.")
            == [["meet", "at", "five", "no", "wait"]])
        #expect(
            SpokenCorrections.correctableSpans(in: "Hi. I think we should ship. Actually, scratch that. Let's wait.")
                == [["i", "think", "we", "should", "ship", "actually", "scratch", "that"]])
    }

    @Test func noSpansInOrdinaryProse() {
        #expect(SpokenCorrections.correctableSpans(in: "There was no wait at the clinic.").isEmpty)
        #expect(SpokenCorrections.correctableSpans(in: "Actually, I think five is fine.").isEmpty)
    }

    @Test func aTwoWordCueAfterAPeriodStillSwapsAValue() {
        // The speech model often writes the pause before "no wait" as a
        // sentence end.
        let rules = RulesRefiner()
        #expect(rules.refineSync("I'll send the notes on Thursday. No wait, Friday morning.")
            == "I'll send the notes on Friday morning.")
        #expect(rules.refineSync("Call them today. No wait, tomorrow.") == "Call them tomorrow.")
    }

    @Test func aOneWordCueAfterAPeriodIsLeftAlone() {
        let rules = RulesRefiner()
        #expect(rules.refineSync("We meet Monday. No, Tuesday we rest.")
            == "We meet Monday. No, Tuesday we rest.")
    }
}
