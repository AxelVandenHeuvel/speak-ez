import Testing
@testable import SpeakEzKit

@Suite struct LivePreviewTests {
    @Test func previewTextAppliesRules() {
        let rules = RulesRefiner()
        #expect(LivePreview.previewText(heard: "um so we ship", rules: rules) == "So we ship")
        // Cleanup off: shown exactly as heard.
        #expect(LivePreview.previewText(heard: "um so", rules: nil) == "um so")
    }

    @Test func sentenceStartIsLoweredExceptAcronymsAndI() {
        #expect(LivePreview.lowercasingSentenceStart("Then we ship") == "then we ship")
        #expect(LivePreview.lowercasingSentenceStart("AWS is down") == "AWS is down")
        #expect(LivePreview.lowercasingSentenceStart("I think so") == "I think so")
        #expect(LivePreview.lowercasingSentenceStart("") == "")
    }
}
