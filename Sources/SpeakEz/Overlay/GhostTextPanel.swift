import AppKit
import SpeakEzKit

/// Gray "ghost" text drawn exactly where the dictated text will be inserted,
/// showing what is being heard while the user is still talking, the way
/// inline code completions look: it continues from the cursor and wraps at
/// the field's text edges, at the field's line height, like typed text.
///
/// A borderless, transparent, click-through, non-activating panel: it never
/// takes focus, so the real text still lands in the app underneath.
@MainActor
final class GhostTextPanel {
    private let panel: NSPanel
    private let textView = GhostTextView()
    private var caret: LivePreview.Caret?

    /// The newest words are what matter; older ones scroll off the front.
    private static let maxLines = 4

    init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.contentView = textView
    }

    /// Anchors the ghost text to the caret (AppKit screen coordinates).
    func attach(to caret: LivePreview.Caret) {
        self.caret = caret
    }

    var isAttached: Bool { caret != nil }

    func show(_ text: String) {
        guard let caret, !text.isEmpty,
            let screen = NSScreen.screens.first(where: { $0.frame.intersects(caret.rect) })
                ?? NSScreen.main
        else {
            hide()
            return
        }
        let visible = screen.visibleFrame
        let layout = LivePreview.inlineLayout(caret: caret, visibleFrame: visible)
        let font = NSFont.systemFont(ofSize: LivePreview.fontSize(forCaretHeight: layout.lineHeight))

        let fitted = Self.fitTail(of: text, layout: layout, font: font)
        textView.text = fitted.string
        let height = min(fitted.height, layout.top - visible.minY)
        panel.setFrame(
            NSRect(x: layout.left, y: layout.top - height, width: layout.width, height: height),
            display: true)
        textView.needsDisplay = true
        panel.orderFrontRegardless()
    }

    func hide() {
        panel.orderOut(nil)
        textView.text = nil
    }

    /// Hides and forgets the caret, ready for the next dictation.
    func reset() {
        hide()
        caret = nil
    }

    /// The text styled as a paragraph continuing from the caret, cut from
    /// the front (at word boundaries, marked "…") until it fits `maxLines`.
    private static func fitTail(of text: String, layout: LivePreview.InlineLayout, font: NSFont)
        -> (string: NSAttributedString, height: CGFloat)
    {
        let paragraph = NSMutableParagraphStyle()
        paragraph.firstLineHeadIndent = layout.firstLineIndent
        paragraph.minimumLineHeight = layout.lineHeight
        paragraph.maximumLineHeight = layout.lineHeight
        paragraph.lineBreakMode = .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: NSColor.systemGray, .paragraphStyle: paragraph,
        ]
        let maxHeight = layout.lineHeight * CGFloat(maxLines) + 0.5

        var words = text.split(separator: " ", omittingEmptySubsequences: true)
        var shown = text
        while true {
            let string = NSAttributedString(string: shown, attributes: attributes)
            let height = string.boundingRect(
                with: NSSize(width: layout.width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            ).height.rounded(.up)
            if height <= maxHeight || words.count <= 1 {
                return (string, max(height, layout.lineHeight))
            }
            words.removeFirst()
            shown = "…" + words.joined(separator: " ")
        }
    }
}

/// Draws the ghost paragraph from the top-left, with no insets, so the first
/// glyph lands exactly on the caret.
private final class GhostTextView: NSView {
    var text: NSAttributedString?

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        text?.draw(
            with: bounds, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    }
}
