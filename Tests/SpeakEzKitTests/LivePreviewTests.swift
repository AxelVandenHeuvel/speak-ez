import CoreGraphics
import Testing
@testable import SpeakEzKit

@Suite struct LivePreviewTests {
    // MARK: - Display text

    @Test func shortTextIsShownAsIs() {
        #expect(LivePreview.displayText("  Hello there ", audioWasTrimmed: false) == "Hello there")
        #expect(LivePreview.displayText("   ", audioWasTrimmed: false) == "")
    }

    @Test func trimmedAudioGetsAnEllipsis() {
        #expect(LivePreview.displayText("and then we ship", audioWasTrimmed: true)
            == "…and then we ship")
    }

    @Test func longTextKeepsTheTailAtAWordBoundary() {
        let text = "one two three four five six seven"
        let shown = LivePreview.displayText(text, audioWasTrimmed: false, maxCharacters: 14)
        // The 14-char tail is "ive six seven"; the partial word is dropped.
        #expect(shown == "…six seven")
    }

    @Test func previewTextAppliesRulesAndMidSentenceCase() {
        let rules = RulesRefiner()
        #expect(LivePreview.previewText(heard: "um so we ship", audioWasTrimmed: false, rules: rules)
            == "So we ship")
        // A trimmed window starts mid-sentence.
        #expect(LivePreview.previewText(heard: "then we ship", audioWasTrimmed: true, rules: rules)
            == "then we ship")
        #expect(LivePreview.previewText(heard: "AWS is down", audioWasTrimmed: true, rules: rules)
            == "AWS is down")
        #expect(LivePreview.previewText(heard: "I think so", audioWasTrimmed: true, rules: rules)
            == "I think so")
        // Cleanup off: shown exactly as heard.
        #expect(LivePreview.previewText(heard: "um so", audioWasTrimmed: false, rules: nil)
            == "um so")
    }

    // MARK: - Geometry

    @Test func convertsAccessibilityToAppKitCoordinates() {
        let ax = CGRect(x: 100, y: 200, width: 2, height: 20)
        let appKit = LivePreview.appKitRect(fromAccessibility: ax, primaryScreenHeight: 1000)
        #expect(appKit == CGRect(x: 100, y: 780, width: 2, height: 20))
    }

    @Test func rejectsImplausibleCarets() {
        #expect(LivePreview.isPlausibleCaret(CGRect(x: 300, y: 400, width: 1, height: 18)))
        #expect(!LivePreview.isPlausibleCaret(.zero))
        #expect(!LivePreview.isPlausibleCaret(CGRect(x: 0, y: 0, width: 1, height: 18)))
        // Whole text view instead of a caret.
        #expect(!LivePreview.isPlausibleCaret(CGRect(x: 300, y: 400, width: 600, height: 400)))
        #expect(!LivePreview.isPlausibleCaret(CGRect(x: 300, y: 400, width: 1, height: 2)))
    }

    @Test func fontSizeFollowsCaretHeightWithinBounds() {
        #expect(LivePreview.fontSize(forCaretHeight: 14) == 12)  // TextEdit, 12 pt
        #expect(LivePreview.fontSize(forCaretHeight: 4) == 11)
        #expect(LivePreview.fontSize(forCaretHeight: 100) == 28)
    }

    private let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)

    @Test func ghostContinuesFromTheCaretAndWrapsAtTheFieldEdges() {
        let caret = LivePreview.Caret(
            rect: CGRect(x: 300, y: 500, width: 1, height: 14), textLeft: 157, textRight: 700)
        let layout = LivePreview.inlineLayout(caret: caret, visibleFrame: screen)
        #expect(layout == LivePreview.InlineLayout(
            left: 157, right: 700, firstLineIndent: 143, top: 514, lineHeight: 14))
    }

    @Test func withoutFieldEdgesTheGhostStartsAtTheCaret() {
        let caret = LivePreview.Caret(rect: CGRect(x: 300, y: 500, width: 1, height: 14))
        let layout = LivePreview.inlineLayout(caret: caret, visibleFrame: screen)
        #expect(layout.left == 300)
        #expect(layout.right == 820)
        #expect(layout.firstLineIndent == 0)
    }

    @Test func ghostStaysOnScreen() {
        let caret = LivePreview.Caret(rect: CGRect(x: 800, y: 500, width: 1, height: 14))
        let layout = LivePreview.inlineLayout(caret: caret, visibleFrame: screen)
        #expect(layout.right == 1000)
    }

    @Test func caretAtTheRightEdgeStartsTheGhostOnTheNextLine() {
        let caret = LivePreview.Caret(
            rect: CGRect(x: 690, y: 500, width: 1, height: 14), textLeft: 157, textRight: 700)
        let layout = LivePreview.inlineLayout(caret: caret, visibleFrame: screen)
        #expect(layout.firstLineIndent == 0)
        #expect(layout.top == 500)
    }

    @Test func implausibleFieldEdgesAreIgnored() {
        // A field reported to the right of the caret.
        let caret = LivePreview.Caret(
            rect: CGRect(x: 300, y: 500, width: 1, height: 14), textLeft: 400, textRight: 700)
        let layout = LivePreview.inlineLayout(caret: caret, visibleFrame: screen)
        #expect(layout.left == 300)
        #expect(layout.firstLineIndent == 0)
    }
}
