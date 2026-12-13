import AppKit
import ApplicationServices
import SpeakEzKit

/// Finds the on-screen position of the text cursor in whatever app has
/// focus, through the Accessibility API (already granted for text insertion).
///
/// Coverage depends on the app: native AppKit text views, Safari, and most
/// system apps answer; Chromium and Electron apps (Chrome, Slack, VS Code)
/// only expose their text once asked to via `AXManualAccessibility`, which
/// is set the first time each such app is seen. Apps that cannot answer
/// return nil and the preview falls back to the recording capsule.
enum CaretLocator {
    /// AX calls block until the target app answers; a hung app must not
    /// stall the preview, so give up quickly.
    private static let messagingTimeout: Float = 0.25

    /// The caret in AppKit screen coordinates, or nil. Runs the AX queries
    /// off the main thread.
    static func locate() async -> LivePreview.Caret? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            return nil
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let found = await Task.detached(priority: .userInitiated) {
            caret(pid: pid)
        }.value
        guard let found else { return nil }
        // Only y flips between the two coordinate systems; x edges carry over.
        return LivePreview.Caret(
            rect: LivePreview.appKitRect(
                fromAccessibility: found.rect, primaryScreenHeight: primaryHeight),
            textLeft: found.textLeft, textRight: found.textRight)
    }

    // MARK: - Accessibility queries (any thread)

    /// The caret in Accessibility coordinates (y down from the top of the
    /// primary screen; x is the same in both systems).
    private nonisolated static func caret(pid: pid_t) -> LivePreview.Caret? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        enableChromiumAccessibility(app)

        guard let focused = copyElement(app, kAXFocusedUIElementAttribute) else { return nil }
        AXUIElementSetMessagingTimeout(focused, messagingTimeout)

        guard let selection = copyValue(focused, kAXSelectedTextRangeAttribute),
            let range = cfRange(selection)
        else { return nil }
        let caretIndex = range.location + range.length

        let edges = textEdges(focused, caretIndex: caretIndex)
        func caret(_ rect: CGRect) -> LivePreview.Caret? {
            guard LivePreview.isPlausibleCaret(rect) else { return nil }
            return LivePreview.Caret(rect: rect, textLeft: edges?.left, textRight: edges?.right)
        }

        // Measure from the characters around the caret: apps answer those
        // reliably, while the zero-length "caret" range is often off (TextEdit
        // reports it a full line too high).
        let before = character(focused, at: caretIndex - 1)
        let after = character(focused, at: caretIndex)

        if let before, let rect = bounds(focused, CFRange(location: caretIndex - 1, length: 1)) {
            if !before.isNewline, let found = caret(
                CGRect(x: rect.maxX, y: rect.minY, width: 1, height: rect.height))
            {
                return found
            }
            // Caret at the start of a line: one line below the newline.
            if before.isNewline, after.map({ !$0.isNewline }) != true, let left = edges?.left,
                let found = caret(
                    CGRect(x: left, y: rect.minY + rect.height, width: 1, height: rect.height))
            {
                return found
            }
        }
        if let after, !after.isNewline,
            let rect = bounds(focused, CFRange(location: caretIndex, length: 1)),
            let found = caret(CGRect(x: rect.minX, y: rect.minY, width: 1, height: rect.height))
        {
            return found
        }
        // Empty field: only the zero-length query is left.
        if let rect = bounds(focused, CFRange(location: caretIndex, length: 0)),
            let found = caret(rect)
        {
            return found
        }
        return nil
    }

    /// Where text lines start and end in the field, in screen x: the start of
    /// the caret's line, and the field's right edge less the same margin.
    private nonisolated static func textEdges(_ element: AXUIElement, caretIndex: Int)
        -> (left: CGFloat, right: CGFloat)?
    {
        guard let frame = frame(of: element), frame.width > 0 else { return nil }
        var left = frame.minX
        if let lineValue = parameterized(
            element, kAXLineForIndexParameterizedAttribute, index: caretIndex),
            let line = (lineValue as? NSNumber)?.intValue,
            let rangeValue = parameterized(
                element, kAXRangeForLineParameterizedAttribute, index: line),
            let lineRange = cfRange(rangeValue),
            let first = bounds(element, CFRange(location: lineRange.location, length: 1)),
            first.minX >= frame.minX, first.minX < frame.maxX
        {
            left = first.minX
        }
        return (left, frame.maxX - (left - frame.minX))
    }

    private nonisolated static func frame(of element: AXUIElement) -> CGRect? {
        guard let positionValue = copyValue(element, kAXPositionAttribute),
            let sizeValue = copyValue(element, kAXSizeAttribute),
            CFGetTypeID(positionValue) == AXValueGetTypeID(),
            CFGetTypeID(sizeValue) == AXValueGetTypeID()
        else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &position),
            AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        else { return nil }
        return CGRect(origin: position, size: size)
    }

    /// Chromium-based apps build their accessibility tree only for assistive
    /// tech. This flag asks them to; harmless for apps that do not know it.
    private nonisolated static func enableChromiumAccessibility(_ app: AXUIElement) {
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    private nonisolated static func copyValue(_ element: AXUIElement, _ attribute: String)
        -> CFTypeRef?
    {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
        else { return nil }
        return value
    }

    private nonisolated static func copyElement(_ element: AXUIElement, _ attribute: String)
        -> AXUIElement?
    {
        guard let value = copyValue(element, attribute),
            CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return (value as! AXUIElement)
    }

    private nonisolated static func cfRange(_ value: CFTypeRef) -> CFRange? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
        return range
    }

    private nonisolated static func parameterized(
        _ element: AXUIElement, _ attribute: String, _ range: CFRange
    ) -> CFTypeRef? {
        var range = range
        guard let rangeValue = AXValueCreate(.cfRange, &range) else { return nil }
        return parameterized(element, attribute, value: rangeValue)
    }

    private nonisolated static func parameterized(
        _ element: AXUIElement, _ attribute: String, index: Int
    ) -> CFTypeRef? {
        parameterized(element, attribute, value: index as CFNumber)
    }

    private nonisolated static func parameterized(
        _ element: AXUIElement, _ attribute: String, value: CFTypeRef
    ) -> CFTypeRef? {
        var result: CFTypeRef?
        guard
            AXUIElementCopyParameterizedAttributeValue(
                element, attribute as CFString, value, &result) == .success
        else { return nil }
        return result
    }

    /// The single character at `index`, or nil outside the text.
    private nonisolated static func character(_ element: AXUIElement, at index: Int) -> Character? {
        guard index >= 0,
            let value = parameterized(
                element, kAXStringForRangeParameterizedAttribute, CFRange(location: index, length: 1)),
            let string = value as? String
        else { return nil }
        return string.first
    }

    private nonisolated static func bounds(_ element: AXUIElement, _ range: CFRange) -> CGRect? {
        guard
            let result = parameterized(element, kAXBoundsForRangeParameterizedAttribute, range),
            CFGetTypeID(result) == AXValueGetTypeID()
        else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(result as! AXValue, .cgRect, &rect) else { return nil }
        return rect
    }
}
