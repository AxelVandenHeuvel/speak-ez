import AppKit
import ApplicationServices
import Carbon.HIToolbox
import SpeakEzKit

/// Types the live transcript into the focused field while the user talks,
/// appending new words at the caret, then revises the words that differ
/// when dictation ends.
///
/// It also reads the text already before the cursor when dictation starts
/// (the context), so a new dictation is spaced after the previous one and
/// "scratch that" can reach back into it.
///
/// Before every edit it checks, through Accessibility, that the same field
/// still has focus and that the text before the caret is what it typed. If
/// the user clicked elsewhere or edited the text, it stops touching the
/// field. The user can recover the final text from History.
@MainActor
final class LiveTyper {
    /// Marks our synthetic keystrokes so the hotkey monitor does not mistake
    /// them for a shortcut typed while the trigger key is held.
    static let eventMarker: Int64 = 0x5EE2_7A7E

    private var pid: pid_t?
    private var element: AXUIElement?
    private var fallbackWindow: AXUIElement?
    private var startedInSecureInput = false

    /// Some editors expose a window but no text or caret. Only carry a
    /// spacing decision across uninterrupted dictations in the same target.
    private struct SpacingTarget: Equatable {
        let pid: pid_t
        let fieldOrWindow: AXUIElement?
    }
    private var spacing = LiveTyping.SpacingMemory<SpacingTarget>()

    func editingInputReceived() {
        spacing.invalidate(keepingPreview: sentEdit)
        // Without an accessible field we cannot check where the cursor
        // went after a click or key press. Never revise blind after that.
        if element == nil { attached = false }
    }

    /// The text before the cursor when dictation started (its last
    /// `contextLength` characters at most).
    private(set) var context = ""
    /// What that stretch of the field holds now: the context, as revised by
    /// us, followed by what we typed.
    private var current = ""
    private var attached = false
    /// Set at dispatch, before the editor can confirm or reject a keystroke.
    /// Stays true even if the field detaches or a correction removes all text.
    private var sentEdit = false
    private var failedChecks = 0
    private var missedAppends = 0
    /// Field problems already in the debug log this dictation.
    private var loggedProblems: Set<String> = []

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

    /// Takes the focused field of the frontmost app as the place to type,
    /// reading the text before the cursor as context. False when typing
    /// there is not possible (password field, nothing focused).
    @discardableResult
    func begin() -> Bool {
        reset()
        startedInSecureInput = IsSecureEventInputEnabled()
        guard !startedInSecureInput,
            let app = NSWorkspace.shared.frontmostApplication
        else {
            spacing.invalidate()
            return false
        }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.25)
        pid = app.processIdentifier
        element = Self.element(kAXFocusedUIElementAttribute, of: appElement)
        if element == nil { fallbackWindow = Self.element(kAXFocusedWindowAttribute, of: appElement) }
        let before = element.flatMap(Self.textBeforeCaret)
        let target = SpacingTarget(pid: app.processIdentifier, fieldOrWindow: element ?? fallbackWindow)
        spacing.begin(in: target, context: before)
        context = before ?? ""
        NSLog(
            "LiveTyper: typing into %@ (%@)", app.bundleIdentifier ?? "an unknown app",
            element.flatMap { Self.role(of: $0) } ?? "no focused element")
        current = context
        attached = true
        return true
    }

    /// True only when this preview landed. If an editor was busy, the
    /// caller can try the latest version again on the next tick.
    @discardableResult
    func update(to live: String, applyCorrections: Bool, fixCapitalization: Bool = true) async -> Bool {
        await serially {
            guard self.attached, !self.busy else { return false }
            let placed =
                applyCorrections
                ? LiveTyping.correctAcross(context: self.context, dictated: live)
                : (keptContext: self.context, dictated: live)
            let desired =
                placed.keptContext
                + LiveTyping.typeable(
                    LiveTyping.joining(
                        placed.dictated, after: placed.keptContext,
                        fallbackSpacing: self.spacing.fallback, fixCapitalization: fixCapitalization))
            guard desired != self.current else { return true }
            guard self.fieldIsIntact() else { return false }
            return await self.revise(to: desired)
        }
    }

    /// Runs field edits one at a time, in the order they were asked for: a
    /// live update still landing must finish before the final text (or a
    /// revert) starts editing.
    private func serially(_ work: @escaping @MainActor () async -> Bool) async -> Bool {
        let previous = lastEdit
        let task = Task { @MainActor in
            _ = await previous?.value
            return await work()
        }
        lastEdit = task
        return await task.value
    }

    private var lastEdit: Task<Bool, Never>?

    /// Resolve the final action once, after any in-flight preview has
    /// landed. Pasting is only an initial insertion, never error recovery.
    func finish(
        keptContext: String, final: String, fixCapitalization: Bool = true, appendOnly: Bool = false
    ) async -> InsertionOutcome {
        busy = true
        defer {
            busy = false
            reset()
        }
        _ = await lastEdit?.value
        if startedInSecureInput || IsSecureEventInputEnabled() {
            spacing.invalidate()
            return .blockedBySecureInput
        }

        // Some editors briefly report a stale caret after input. Give the
        // field a chance to catch up without moving the user's selection.
        if attached, sentEdit, !checkField(shows: current) {
            try? await Task.sleep(for: .milliseconds(150))
        }
        let intact = attached && fieldIsIntact()
        let action = LiveTyping.finalAction(
            context: context, keptContext: keptContext, final: final,
            sentEdit: sentEdit, fieldIntact: intact,
            fallbackSpacing: spacing.fallback, fixCapitalization: fixCapitalization,
            appendOnlyFrom: appendOnly ? current : nil)
        let outcome: InsertionOutcome
        switch action {
        case .paste(let text):
            outcome = text.isEmpty ? .inserted : TextInserter().insert(text)
        case .revise(let desired):
            outcome = await revise(to: desired) ? .inserted : .unconfirmed
        case .leaveAlone:
            outcome = .unconfirmed
        }
        spacing.finish(final: final, inserted: outcome == .inserted)
        return outcome
    }

    /// Puts the field back as it was, including any earlier text a spoken
    /// correction removed. A finish in progress already owns the field.
    func revert() async {
        guard !busy else { return }
        _ = await finish(keptContext: context, final: "")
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
        guard current != desired else { return true }
        guard let field = focusedField(), let caret = Self.selectedRange(field), caret.length == 0
        else {
            // No readable selection: type blind, give the app time, trust it.
            let edit = LiveTyping.edit(from: current, to: desired)
            send(edit)
            try? await Task.sleep(for: .milliseconds(100 + 2 * (edit.deleteCount + edit.insert.count)))
            current = desired
            return true
        }
        let base = caret.location - current.utf16.count
        guard base >= 0 else { return false }

        if desired.hasPrefix(current) {
            return await append(to: desired, in: field, at: caret.location)
        }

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
                    let now = Self.selectedRange(field)
                    NSLog(
                        "LiveTyper: the field did not confirm an edit (caret expected at %d, is at %d+%d)",
                        landed, now?.location ?? -1, now?.length ?? -1)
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
        guard checkField(shows: desired) else { return false }
        current = desired
        return true
    }

    /// Ordinary growth needs no selection changes. Setting an unchanged
    /// AX range can reset a browser editor's selection or interrupt input.
    private func append(to desired: String, in field: AXUIElement, at caret: Int) async -> Bool {
        let suffix = String(desired.dropFirst(current.count))
        let length = Self.characterCount(field)
        typeOverSelection(suffix)
        let end = caret + suffix.utf16.count
        if await waitForCaret(field, at: end, events: suffix.count), checkField(shows: desired) {
            current = desired
            missedAppends = 0
            return true
        }

        // Allow a busy editor to catch up. If it accepted only part of the
        // edit, require both its exact text and the corresponding caret
        // movement before retrying the rest. Never guess at a deletion.
        try? await Task.sleep(for: .milliseconds(400))
        guard let selection = Self.selectedRange(field), selection.length == 0 else {
            attached = false
            return false
        }
        if selection.location == end, checkField(shows: desired) {
            current = desired
            missedAppends = 0
            return true
        }
        guard let length, let newLength = Self.characterCount(field),
            let partial = LiveTyping.partialAppend(
                from: current, to: desired, added: newLength - length,
                caretAdvance: selection.location - caret),
            checkField(shows: partial, requireText: true)
        else {
            NSLog("LiveTyper: could not verify the appended text, detaching")
            attached = false
            return false
        }
        missedAppends = partial == current ? missedAppends + 1 : 0
        if missedAppends >= Self.maximumFailedChecks { attached = false }
        current = partial
        return false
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
        return Self.element(kAXFocusedUIElementAttribute, of: appElement)
    }

    private func reset() {
        pid = nil
        element = nil
        fallbackWindow = nil
        startedInSecureInput = false
        context = ""
        current = ""
        attached = false
        sentEdit = false
        failedChecks = 0
        missedAppends = 0
        loggedProblems = []
    }

    // MARK: - Safety check

    /// Whether the field we type into still has focus and ends, at the
    /// caret, with the context and what we typed. Fields that do not report
    /// their text are trusted as long as focus has not moved.
    private func fieldIsIntact() -> Bool {
        let problem = fieldProblem(shows: current)
        let intact = problem == nil
        if let problem, loggedProblems.insert(problem).inserted {
            NSLog("LiveTyper: skipping an update, %@", problem)
        }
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

    /// Whether the field still has focus and ends, at the caret, with
    /// `expected`.
    private func checkField(shows expected: String, requireText: Bool = false) -> Bool {
        fieldProblem(shows: expected, requireText: requireText) == nil
    }

    /// Why the field does not show `expected` at the caret (for the debug
    /// log; never the text itself), or nil when it does.
    private func fieldProblem(shows expected: String, requireText: Bool = false) -> String? {
        guard !IsSecureEventInputEnabled() else { return "secure input is active" }
        guard let pid, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            return "another app is frontmost"
        }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.25)
        if let fallbackWindow, Self.element(kAXFocusedWindowAttribute, of: appElement) != fallbackWindow {
            return "focus moved to another window"
        }
        guard let focused = Self.element(kAXFocusedUIElementAttribute, of: appElement) else {
            // Some editors expose only their window.
            return element == nil && !requireText ? nil : "the app stopped reporting a focused field"
        }
        if let element, !CFEqual(element, focused) { return "focus moved to another element" }
        guard !expected.isEmpty else { return nil }

        guard let selection = Self.selectedRange(focused) else {
            return requireText ? "the caret is unavailable" : nil
        }
        guard selection.length == 0 else {
            return "\(selection.length) characters are selected"
        }
        let length = (expected as NSString).length
        guard selection.location >= length else {
            return "the caret is at \(selection.location), before the \(length) typed characters end"
        }
        guard
            let before = Self.string(
                focused, CFRange(location: selection.location - length, length: length))
        else { return requireText ? "the typed text is unavailable" : nil }
        guard LiveTyping.fieldShowsTyped(before, typed: expected) else {
            let a = Array(before.utf16)
            let b = Array(expected.utf16)
            let differs =
                zip(a, b).enumerated().first { $0.element.0 != $0.element.1 }?.offset
                ?? min(a.count, b.count)
            return "the text before the caret differs from character \(differs) of \(length)"
        }
        return nil
    }

    private static func role(of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value) == .success
        else { return nil }
        return value as? String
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
            if end < units.count {
                // End the keystroke after a space so the app never draws
                // half a word between two keystrokes ("is re" before
                // "ready"); a word longer than a keystroke is split anyway.
                if let space = units[start..<end].lastIndex(of: 0x20), space > start {
                    end = space + 1
                }
                // Never split a surrogate pair across keystrokes.
                if UTF16.isLeadSurrogate(units[end - 1]) { end -= 1 }
            }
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
            if down { sentEdit = true }
            event.post(tap: .cgSessionEventTap)
        }
    }

    // MARK: - Accessibility

    private static func element(_ attribute: String, of app: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(app, attribute as CFString, &value)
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
        guard let selection = selectedRange(element) else { return nil }
        // Replacing a selection must never inherit a previous separator.
        guard selection.length == 0 else { return "" }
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

    private static func characterCount(_ element: AXUIElement) -> Int? {
        var value: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(
                element, kAXNumberOfCharactersAttribute as CFString, &value) == .success
        else { return nil }
        return value as? Int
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
