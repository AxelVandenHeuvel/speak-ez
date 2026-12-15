import Testing
@testable import SpeakEzKit

/// Cases are real model outputs seen in dictation history.
@Suite struct AIOutputGuardTests {
    private let vocabulary = ["tmux", "herdr"]

    private func accept(_ input: String, _ output: String) -> String? {
        AIOutputGuard.accept(input: input, output: output, vocabulary: vocabulary)
    }

    // MARK: - Rejected

    @Test func rejectsAppendedVocabulary() {
        #expect(accept(
            "Run this on my phone to test. How do I do that?",
            "Run this on my phone to test. How do I do that? tmux, herdr") == nil)
    }

    @Test func rejectsEchoedSpellingsParagraph() {
        let input = "I have a keyboard I bought a long time ago second hand and it stopped working."
        let output = """
            Preferred spellings for jargon: tmux, herdr

            I have a keyboard. I bought it a long time ago secondhand, and it stopped working.
            """
        #expect(accept(input, output) == nil)
    }

    @Test func rejectsEchoedTranscriptLabel() {
        let input = "But this is just the information that I have right now so let me know."
        #expect(accept(input, "Transcript:\n\n" + input) == nil)
        #expect(accept(input, "Transcript: " + input) == nil)
    }

    @Test func rejectsAnsweringTheDictation() {
        #expect(accept(
            "What is an S3 bucket?",
            "An S3 bucket is a container for objects stored in Amazon S3.") == nil)
    }

    @Test func rejectsDroppedSentence() {
        #expect(accept(
            "Run this on my phone to test. How do I do that?",
            "Run this on my phone to test.") == nil)
    }

    @Test func rejectsMangledVocabulary() {
        #expect(accept(
            "I opened tmux and the herdr pane was empty",
            "I opened tmux and the hered pane was empty.") == nil)
    }

    @Test func rejectsEmptyAndWildLengths() {
        #expect(accept("Push it.", "   ") == nil)
        #expect(accept("Push it to the main branch now please.", "Push.") == nil)
    }

    @Test func rejectsDroppingAMeaningfulWord() {
        // Seen in a real recording: the model dropped "instead".
        #expect(accept("I'll email them tonight instead.", "I'll email them tonight.") == nil)
        #expect(accept("We should not ship it today.", "We should ship it today.") == nil)
        #expect(accept("Send the draft to Maria tomorrow.", "Send the draft tomorrow.") == nil)
    }

    @Test func rejectsAddingANegation() {
        #expect(accept("Please send the email.", "Please do not send the email.") == nil)
        #expect(accept("We should ship it.", "We shouldn't ship it.") == nil)
        #expect(accept("We can go.", "We can never go.") == nil)
    }

    @Test func diagnosticReasonsOmitDictatedWordsAndVocabulary() {
        for (input, output, terms) in [
            ("Call Fitzroy now.", "Call now.", []),
            ("Call Fitzroy now.", "Call now.", ["Fitzroy"]),
            ("Call now.", "Fitzroy: Call now.", []),
        ] {
            guard case .rejected(let reason) = AIOutputGuard.verdict(
                input: input, output: output, vocabulary: terms)
            else {
                Issue.record("Unexpected acceptance")
                continue
            }
            #expect(!reason.lowercased().contains("fitzroy"))
        }
    }

    // MARK: - Accepted

    @Test func acceptsDroppingFillersRepeatsAndSmallWords() {
        #expect(accept("So um I want to uh see if this works.", "I want to see if this works.")
            == "I want to see if this works.")
        #expect(accept("We need the the new build.", "We need the new build.")
            == "We need the new build.")
        #expect(accept(
            "It is ready for testing. And I'll send the notes Friday.",
            "It is ready for testing. I'll send the notes Friday.")
            == "It is ready for testing. I'll send the notes Friday.")
    }

    @Test func acceptsGrammarFixes() {
        #expect(accept("Or is it language tool?", "Or is it a language tool?")
            == "Or is it a language tool?")
        #expect(accept(
            "Why do we need like a cloud provider like AWS and Cloudflare?",
            "Why do we need a cloud provider like AWS and Cloudflare?")
            == "Why do we need a cloud provider like AWS and Cloudflare?")
    }

    @Test func acceptsVocabularyTheSpeakerSaid() {
        #expect(accept("open tmux and run herdr", "Open tmux and run herdr.")
            == "Open tmux and run herdr.")
    }

    @Test func acceptsLabelTheSpeakerSaid() {
        #expect(accept("note: buy milk", "Note: Buy milk.") == "Note: Buy milk.")
    }

    @Test func unwrapsQuotes() {
        #expect(accept("push it", "\"Push it.\"") == "Push it.")
        #expect(accept("push it", "“Push it.”") == "Push it.")
    }

    // MARK: - Spoken self-corrections

    private func acceptCorrection(_ input: String, _ output: String) -> String? {
        AIOutputGuard.accept(
            input: input, output: output, vocabulary: vocabulary, allowCorrections: true)
    }

    @Test func acceptsInlineCorrection() {
        let input = "Send it to Anna, I mean Maria, before lunch tomorrow."
        let output = "Send it to Maria before lunch tomorrow."
        #expect(acceptCorrection(input, output) == output)
        #expect(acceptCorrection("Meet at five, no wait, six.", "Meet at six.") == "Meet at six.")
    }

    @Test func acceptsTakingBackAWholeSentence() {
        let input = "I think we should ship. Actually delete that last sentence. Let's wait."
        #expect(acceptCorrection(input, "Let's wait.") == "Let's wait.")
        // Only when corrections are on.
        #expect(accept(input, "Let's wait.") == nil)
    }

    @Test func correctionMayTakeBackAVocabularyTerm() {
        #expect(acceptCorrection("Open tmux, I mean herdr, and check the logs.", "Open herdr and check the logs.")
            == "Open herdr and check the logs.")
    }

    @Test func correctionCannotInventAVocabularyTerm() {
        #expect(acceptCorrection("Open the shell, no wait, the editor.", "Open the editor. herdr") == nil)
    }

    @Test func rejectsDroppingWordsAfterTheCue() {
        #expect(acceptCorrection(
            "Meet at five, no wait, six. Bring the slides and the demo laptop for the client.",
            "Meet at six.") == nil)
    }

    @Test func correctionsDoNotExcuseDropsWithoutACue() {
        #expect(acceptCorrection(
            "Run this on my phone to test. How do I do that?",
            "Run this on my phone to test.") == nil)
        #expect(acceptCorrection(
            "There was no wait at the clinic, so we went home early today.",
            "We went home early today.") == nil)
    }

    @Test func correctionsDoNotExcuseAnswering() {
        #expect(acceptCorrection(
            "What is an S3 bucket, I mean an S3 object?",
            "An S3 object is a file stored in an S3 bucket along with its metadata.") == nil)
    }

    // MARK: - Vocabulary re-application

    @Test func vocabularyOnlyRestoresSpellingWithoutOtherEdits() {
        let refiner = RulesRefiner.vocabularyOnly([VocabTerm(text: "tmux", aliases: ["tea mux"])])
        #expect(refiner.refineSync("um, open Tmux or tea mux") == "um, open tmux or tmux")
    }

    @Test func aStutterFragmentMayBeDropped() {
        let input = "Showing that I yos use these tools."
        let output = "Showing that I use these tools."
        #expect(AIOutputGuard.accept(input: input, output: output, vocabulary: []) == nil)
        #expect(AIOutputGuard.accept(
            input: input, output: output, vocabulary: [], fragments: ["yos"]) == output)
    }

    @Test func onlyShortLowercaseWordsAreFragmentCandidates() {
        let candidates = AIOutputGuard.fragmentCandidates(
            in: "I yos use the PCB on my GK61 keyboard, wh what")
        #expect(candidates == ["yos", "use", "the", "on", "my", "wh", "what"])
    }
}
