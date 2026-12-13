import CoreGraphics
import Foundation

/// Pure helpers for the live preview: gray ghost text of what is being
/// heard, drawn at the text cursor while the user is still talking.
///
/// The preview re-transcribes only the most recent stretch of audio, so its
/// cost stays flat no matter how long the recording runs. It is a preview
/// only: the inserted text always comes from transcribing the full recording.
public enum LivePreview {
    /// Where the text cursor is, plus the horizontal extent of the text
    /// on its line, so ghost text can wrap exactly like inserted text would.
    /// All in AppKit screen coordinates.
    public struct Caret: Equatable, Sendable {
        /// The insertion point: x where the next character starts, y/height
        /// of the line it sits on.
        public var rect: CGRect
        /// Where lines of text start and end in the focused field, when the
        /// app reports it. Nil means unknown.
        public var textLeft: CGFloat?
        public var textRight: CGFloat?

        public init(rect: CGRect, textLeft: CGFloat? = nil, textRight: CGFloat? = nil) {
            self.rect = rect
            self.textLeft = textLeft
            self.textRight = textRight
        }
    }

    /// How ghost text is laid out: a block from `left` to `right` whose
    /// first line is indented to start at the caret, like a paragraph the
    /// inserted text would continue.
    public struct InlineLayout: Equatable, Sendable {
        public var left: CGFloat
        public var right: CGFloat
        /// The first line starts this far in from `left` (at the caret).
        public var firstLineIndent: CGFloat
        /// Top edge (AppKit y) of the first ghost line.
        public var top: CGFloat
        public var lineHeight: CGFloat

        public var width: CGFloat { right - left }
    }

    /// How much trailing audio each preview pass transcribes. Fits inside
    /// one Parakeet window (15 s), so a pass is a single model inference.
    public static let audioWindowSeconds: Double = 14

    /// Minimum new audio before another preview pass is worth running.
    public static let minimumNewAudioSeconds: Double = 0.35

    /// Turns what a preview pass heard into the text to preview: the same
    /// rules cleanup the final text gets (when cleanup is on), and no
    /// sentence-start capital when the audio window began mid-sentence.
    public static func previewText(
        heard: String, audioWasTrimmed: Bool, rules: RulesRefiner?
    ) -> String {
        let text = rules?.refineSync(heard) ?? heard
        guard audioWasTrimmed, let first = text.first, first.isUppercase else { return text }
        // Leave acronyms ("AWS") and "I" alone.
        let firstWord = text.prefix { !$0.isWhitespace && $0.isLetter }
        guard firstWord.count > 1, firstWord.dropFirst().allSatisfy({ !$0.isUppercase }) else {
            return text
        }
        return first.lowercased() + text.dropFirst()
    }

    /// The text to show: the tail of the transcript, cut at a word boundary
    /// and marked with a leading ellipsis when anything was left out,
    /// either here or because the audio itself was trimmed to the window.
    public static func displayText(
        _ transcript: String, audioWasTrimmed: Bool, maxCharacters: Int = 160
    ) -> String {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        guard text.count > maxCharacters else {
            return audioWasTrimmed ? "…" + text : text
        }
        var tail = String(text.suffix(maxCharacters))
        // Drop the partial word the cut landed in.
        if let firstSpace = tail.firstIndex(where: \.isWhitespace) {
            tail = String(tail[tail.index(after: firstSpace)...])
        }
        return "…" + tail.trimmingCharacters(in: .whitespaces)
    }

    /// Converts an Accessibility rect (global, origin at the top-left of the
    /// primary screen, y down) to AppKit screen coordinates (origin at the
    /// bottom-left of the primary screen, y up).
    public static func appKitRect(fromAccessibility rect: CGRect, primaryScreenHeight: CGFloat)
        -> CGRect
    {
        CGRect(
            x: rect.minX, y: primaryScreenHeight - rect.maxY,
            width: rect.width, height: rect.height)
    }

    /// Whether a caret rect reported by an app is usable. Apps that do not
    /// really support the query answer with zero rects, rects at the screen
    /// origin, or the bounds of the whole text view.
    public static func isPlausibleCaret(_ rect: CGRect) -> Bool {
        guard rect.minX.isFinite, rect.minY.isFinite,
            rect.height.isFinite, rect.width.isFinite
        else { return false }
        guard rect.height >= 6, rect.height <= 120 else { return false }
        guard rect.width <= 60 else { return false }
        return !(rect.minX == 0 && rect.minY == 0)
    }

    /// Font size for ghost text that matches the line the caret sits on.
    /// A caret spans the line height, which runs about 1.17x the font size
    /// (TextEdit: 12 pt text, 14 pt caret).
    public static func fontSize(forCaretHeight height: CGFloat) -> CGFloat {
        min(max((height / 1.17).rounded(), 11), 28)
    }

    /// Lays ghost text out where inserted text would go. Lines wrap at the
    /// field's text edges; without them, at `fallbackWidth` past the caret.
    /// When the caret is too close to the right edge for even a short word,
    /// the ghost text starts on the next line, as typed text would.
    public static func inlineLayout(
        caret: Caret, visibleFrame: CGRect, fallbackWidth: CGFloat = 520
    ) -> InlineLayout {
        let line = caret.rect
        let caretX = line.minX
        var left = caret.textLeft ?? caretX
        var right = caret.textRight ?? (caretX + fallbackWidth)
        // A text edge the app got wrong must not push text off the caret.
        if left > caretX || right <= caretX { left = caretX; right = caretX + fallbackWidth }
        left = max(left, visibleFrame.minX)
        right = min(right, visibleFrame.maxX)

        let minimumRoom: CGFloat = 30
        if right - caretX >= minimumRoom {
            return InlineLayout(
                left: left, right: right, firstLineIndent: caretX - left,
                top: line.maxY, lineHeight: line.height)
        }
        return InlineLayout(
            left: left, right: right, firstLineIndent: 0,
            top: line.minY, lineHeight: line.height)
    }
}
