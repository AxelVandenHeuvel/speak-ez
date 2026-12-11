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

    // MARK: - Accepted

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

    // MARK: - Vocabulary re-application

    @Test func vocabularyOnlyRestoresSpellingWithoutOtherEdits() {
        let refiner = RulesRefiner.vocabularyOnly([VocabTerm(text: "tmux", aliases: ["tea mux"])])
        #expect(refiner.refineSync("um, open Tmux or tea mux") == "um, open tmux or tmux")
    }
}
