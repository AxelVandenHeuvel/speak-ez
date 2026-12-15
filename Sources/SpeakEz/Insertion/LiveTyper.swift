import AppKit
import ApplicationServices
import Carbon.HIToolbox
import SpeakEzKit

/// Types the live transcript into the focused field while the user talks,
/// revising it in place with backspaces as the words firm up, then swaps in
/// the final text when dictation ends (like macOS Dictation).
///
/// It also reads the text already before the cursor when dictation starts
/// (the context), so a new dictation is spaced after the previous one and
/// "scratch that" can reach back into it.
///
/// Before every edit it checks, through Accessibility, that the same field
/// still has focus and that the text before the caret is what it typed. If
/// the user clicked elsewhere or edited the text, it stops touching the
/// field (detaches) rather than risk deleting their text, and the final text
/// is then pasted normally.
@MainActor
final class LiveTyper {
    /// Marks our synthetic keystrokes so the hotkey monitor does not mistake
    /// them for a shortcut typed while the trigger key is held.
    static let eventMarker: Int64 = 0x5EE2_7A7E

    private var pid: pid_t?
    private var element: AXUIElement?
    /// The text before the cursor when dictation started (its last
    /// `contextLength` characters at most).
    private(set) var context = ""
    /// What that stretch of the field holds now: the context, as revised by
    /// us, followed by what we typed.
    private var current = ""
    private var attached = false
    private var failedChecks = 0

    /// Checks that failed in a row before giving up on the field: an app can
    /// lag a moment behind the keystrokes it was sent.
    private static let maximumFailedChecks = 5
    private static let backspaceKeyCode = CGKeyCode(kVK_Delete)
    /// CGEvent carries at most 20 UTF-16 units of text per keystroke.
    private static let unicodeChunk = 20
    /// How much text before the cursor to read as context (UTF-16 units):
    /// enough for the last few sentences.
    private static let contextLength = 600

    var isActive: Bool { attached }

    /// Whether the field differs from how it was when dictation started.
    var hasEdited: Bool { current != context }

    /// Takes the focused field of the frontmost app as the place to type,
    /// reading the text before the cursor as context. False when typing
    /// there is not possible (password field, nothing focused).
    @discardableResult
    func begin() -> Bool {
        reset()
        guard !IsSecureEventInputEnabled(),
            let app = NSWorkspace.shared.frontmostApplication
        else { return false }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.25)
        pid = app.processIdentifier
        element = Self.focusedElement(of: appElement)
        if let element { context = Self.textBeforeCaret(element) ?? "" }
        current = context
        attached = true
        return true
    }

    /// Shows the live transcript in the field: typed after the context, with
    /// corrections that reach into the context applied. Does nothing while
    /// the field cannot be confirmed to hold what is expected.
    func update(to live: String, applyCorrections: Bool) {
        guard attached else { return }
        let placed =
            applyCorrections
            ? LiveTyping.correctAcross(context: context, dictated: live)
            : (keptContext: context, dictated: live)
        let desired =
            placed.keptContext
            + LiveTyping.typeable(LiveTyping.joining(placed.dictated, after: placed.keptContext))
        let edit = LiveTyping.edit(from: current, to: desired)
        guard !edit.isEmpty, fieldIsIntact() else { return }
        send(edit)
        current = desired
    }

    /// Ends live typing with `final` placed after `keptContext` (the context,
    /// or the prefix of it that spoken corrections left), revising only the
    /// words that differ and waiting until the field shows the result. False
    /// when the field could not be revised (it changed under us, or never
    /// accepted typing); the caller then pastes `final` instead.
    func finish(keptContext: String, final: String) async -> Bool {
        busy = true
        defer {
            busy = false
            reset()
        }
        guard attached, !IsSecureEventInputEnabled() else { return false }
        let desired = keptContext + LiveTyping.joining(final, after: keptContext)
        let done = await revise(to: desired)
        if !done { NSLog("LiveTyper: could not revise the field, pasting the final text instead") }
        return done
    }

    /// Puts the field back as it was (dictation cancelled or came up empty),
    /// including earlier text a live correction had removed.
    func revert() async {
        // A finish already owns the field (Esc while the final text lands).
        guard !busy else { return }
        busy = true
        defer {
            busy = false
            reset()
        }
        guard attached, current != context else { return }
        _ = await revise(to: context)
    }

    /// True while a finish or revert is still editing the field; a new
    /// dictation must not start typing then.
    private(set) var busy = false

    // MARK: - Revising

    /// Turns the field's `current` into `desired`. Each changed stretch is
    /// selected through Accessibility and typed over, from the end back so
    /// earlier offsets stay valid, waiting for the field to confirm every
    /// step: revising a long dictation touches only what differs and never
    /// races the app. Fields that cannot take a selection get backspaces and
    /// typing from the first difference instead.
    private func revise(to desired: String) async -> Bool {
        guard fieldIsIntact() else { return false }
        guard current != desired else { return true }
        let caretField = focusedField()
        guard let field = caretField, let caret = Self.selectedRange(field), caret.length == 0
        else {
            // No readable selection: type blind, give the app time, trust it.
            let edit = LiveTyping.edit(from: current, to: desired)
            send(edit)
            try? await Task.sleep(for: .milliseconds(100 + 2 * (edit.deleteCount + edit.insert.count)))
            current = desired
            return true
        }
        let base = caret.location - (current as NSString).length

        if let hunks = LiveTyping.hunks(from: current, to: desired),
            await select(field, CFRange(location: caret.location, length: 0))
        {
            for hunk in hunks.reversed() {
                let range = CFRange(location: base + hunk.offset, length: hunk.length)
                guard await select(field, range) else {
                    NSLog("LiveTyper: the field stopped taking selections mid-revision")
                    return false
                }
                if hunk.replacement.isEmpty {
                    send(LiveTyping.Edit(deleteCount: 1, insert: ""))
                } else {
                    typeOverSelection(hunk.replacement)
                }
                let landed = base + hunk.offset + (hunk.replacement as NSString).length
                guard await waitForCaret(field, at: landed, events: hunk.replacement.count)
                else {
                    NSLog("LiveTyper: the field did not confirm an edit")
                    return false
                }
            }
            let end = base + (desired as NSString).length
            _ = await select(field, CFRange(location: end, length: 0))
        } else {
            let edit = LiveTyping.edit(from: current, to: desired)
            send(LiveTyping.Edit(deleteCount: edit.deleteCount, insert: ""))
            typeOverSelection(edit.insert)
            let end = base + (desired as NSString).length
            guard await waitForCaret(field, at: end, events: edit.deleteCount + edit.insert.count)
            else { return false }
        }
        current = desired
        return checkField()
    }

    /// Selects `range` in the field and waits until the app reports it.
    private func select(_ field: AXUIElement, _ range: CFRange) async -> Bool {
        var range = range
        guard let value = AXValueCreate(.cfRange, &range),
            AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value)
                == .success
        else { return false }
        for _ in 0..<60 {
            if let now = Self.selectedRange(field), now.location == range.location,
                now.length == range.length
            {
                return true
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    /// Waits until the caret sits at `location` with nothing selected: the
    /// app has processed the keystrokes sent so far.
    private func waitForCaret(_ field: AXUIElement, at location: Int, events: Int) async -> Bool {
        let attempts = 60 + events / 2
        for _ in 0..<attempts {
            if let now = Self.selectedRange(field), now.location == location, now.length == 0 {
                return true
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    /// Types text over the selection (or at the caret). Line breaks go in as
    /// Shift-Return, which breaks the line without sending in chat apps.
    private func typeOverSelection(_ text: String) {
        guard let source = CGEventSource(stateID: .privateState) else { return }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, line) in lines.enumerated() {
            if index > 0 { post(source: source, key: CGKeyCode(kVK_Return), text: nil, flags: .maskShift) }
            typeUnicode(String(line), source: source)
        }
    }

    private func focusedField() -> AXUIElement? {
        guard let pid else { return nil }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.25)
        return Self.focusedElement(of: appElement)
    }

    private func reset() {
        pid = nil
        element = nil
        context = ""
        current = ""
        attached = false
        failedChecks = 0
    }

    // MARK: - Safety check

    /// Whether the field we type into still has focus and ends, at the
    /// caret, with the context and what we typed. Fields that do not report
    /// their text are trusted as long as focus has not moved.
    private func fieldIsIntact() -> Bool {
        let intact = checkField()
        if intact {
            failedChecks = 0
        } else {
            failedChecks += 1
            if failedChecks >= Self.maximumFailedChecks {
                NSLog("LiveTyper: detaching, the field no longer shows what was typed")
                attached = false
            }
        }
        return intact
    }

    private func checkField() -> Bool {
        guard let pid, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            return false
        }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.25)
        guard let focused = Self.focusedElement(of: appElement) else {
            // Nothing reports focus (some apps never do): trust the app.
            return element == nil
        }
        if let element, !CFEqual(element, focused) { return false }
        guard !current.isEmpty else { return true }

        guard let selection = Self.selectedRange(focused) else { return true }
        guard selection.length == 0 else { return false }
        let length = (current as NSString).length
        guard selection.location >= length else { return false }
        guard
            let before = Self.string(
                focused, CFRange(location: selection.location - length, length: length))
        else { return true }
        return LiveTyping.fieldShowsTyped(before, typed: current)
    }

    // MARK: - Keystrokes

    private func send(_ edit: LiveTyping.Edit) {
        // A private source: the user's held trigger (Option, Command, ...)
        // must not ride along on our keystrokes, or "a" becomes Command-A.
        guard let source = CGEventSource(stateID: .privateState) else { return }
        for _ in 0..<edit.deleteCount {
            post(source: source, key: Self.backspaceKeyCode, text: nil)
        }
        typeUnicode(edit.insert, source: source)
    }

    private func typeUnicode(_ text: String, source: CGEventSource) {
        let units = Array(text.utf16)
        var start = 0
        while start < units.count {
            var end = min(start + Self.unicodeChunk, units.count)
            // Never split a surrogate pair across keystrokes.
            if end < units.count, UTF16.isLeadSurrogate(units[end - 1]) { end -= 1 }
            post(source: source, key: 0, text: Array(units[start..<end]))
            start = end
        }
    }

    private func post(
        source: CGEventSource, key: CGKeyCode, text: [UniChar]?, flags: CGEventFlags = []
    ) {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
            else { continue }
            if var text {
                event.keyboardSetUnicodeString(stringLength: text.count, unicodeString: &text)
            }
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: Self.eventMarker)
            // Posted past the HID layer, which would merge in the modifiers
            // the user is physically holding.
            event.post(tap: .cgSessionEventTap)
        }
    }

    // MARK: - Accessibility

    private static func focusedElement(of app: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value)
                == .success,
            let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        let element = value as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.25)
        return element
    }

    /// The text right before the caret, up to `contextLength` UTF-16 units,
    /// cut at a character boundary. Nil when the field does not say.
    private static func textBeforeCaret(_ element: AXUIElement) -> String? {
        guard let selection = selectedRange(element), selection.length == 0 else { return nil }
        let length = min(selection.location, contextLength)
        guard length > 0 else { return "" }
        guard
            let text = string(
                element, CFRange(location: selection.location - length, length: length))
        else { return nil }
        // A cut through a surrogate pair or combined character drops it.
        return text.first.map { String($0).utf16.count > 1 } == true
            ? String(text.dropFirst()) : text
    }

    private static func selectedRange(_ element: AXUIElement) -> CFRange? {
        var value: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(
                element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
            let value, CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
        return range
    }

    private static func string(_ element: AXUIElement, _ range: CFRange) -> String? {
        var range = range
        guard let rangeValue = AXValueCreate(.cfRange, &range) else { return nil }
        var value: CFTypeRef?
        guard
            AXUIElementCopyParameterizedAttributeValue(
                element, kAXStringForRangeParameterizedAttribute as CFString, rangeValue, &value)
                == .success
        else { return nil }
        return value as? String
    }
}
