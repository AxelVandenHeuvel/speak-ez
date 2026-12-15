import AppKit
import Carbon.HIToolbox

enum InsertionOutcome: Equatable {
    case inserted
    /// A preview or correction may already be in the field. Do not paste again.
    case unconfirmed
    /// A password field (secure input) has focus; we refuse to type into it.
    case blockedBySecureInput
}

/// Puts text at the user's cursor in whatever app has focus.
///
/// Writes to the pasteboard, synthesize Cmd+V, then restore
/// the previous pasteboard contents. This works in virtually every app and is
/// instant regardless of text length.
@MainActor
final class TextInserter {
    private static let vKeyCode: CGKeyCode = 9

    func insert(_ text: String) -> InsertionOutcome {
        guard !IsSecureEventInputEnabled() else {
            return .blockedBySecureInput
        }
        pasteViaClipboard(text)
        return .inserted
    }

    private func pasteViaClipboard(_ text: String) {
        let pasteboard = NSPasteboard.general

        // Snapshot whatever the user had copied so we can put it back.
        let snapshot: [[String: Data]] = (pasteboard.pasteboardItems ?? []).map { item in
            var entry: [String: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    entry[type.rawValue] = data
                }
            }
            return entry
        }

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let ourChangeCount = pasteboard.changeCount

        synthesizePaste()

        // Give the frontmost app time to service the paste before restoring.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            // Only restore if nobody (including the user) touched the
            // pasteboard in the meantime.
            guard pasteboard.changeCount == ourChangeCount else { return }
            pasteboard.clearContents()
            guard !snapshot.isEmpty else { return }
            let items = snapshot.map { entry in
                let item = NSPasteboardItem()
                for (rawType, data) in entry {
                    item.setData(data, forType: NSPasteboard.PasteboardType(rawType))
                }
                return item
            }
            pasteboard.writeObjects(items)
        }
    }

    private func synthesizePaste() {
        guard let source = CGEventSource(stateID: .combinedSessionState) else { return }
        // Avoid the user's still-held modifiers (like fn) leaking into
        // the synthetic keystroke.
        source.setLocalEventsFilterDuringSuppressionState(
            [.permitLocalKeyboardEvents], state: .eventSuppressionStateSuppressionInterval)

        for down in [true, false] {
            guard let event = CGEvent(
                keyboardEventSource: source, virtualKey: Self.vKeyCode, keyDown: down)
            else { continue }
            event.flags = .maskCommand
            event.setIntegerValueField(.eventSourceUserData, value: LiveTyper.eventMarker)
            event.post(tap: .cghidEventTap)
        }
    }
}
