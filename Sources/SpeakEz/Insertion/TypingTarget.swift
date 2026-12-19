import AppKit
import ApplicationServices

/// The UI element identifies the input destination even when its text and
/// selection describe a rendered terminal screen rather than an editor.
struct TypingTarget: Equatable {
    let pid: pid_t
    let bundleIdentifier: String?
    let role: String?
    let element: AXUIElement?
    var window: AXUIElement?

    var isTerminal: Bool {
        guard role == kAXTextAreaRole else { return false }
        switch bundleIdentifier {
        case "com.mitchellh.ghostty", "com.apple.Terminal", "com.googlecode.iterm2":
            return true
        default:
            return false
        }
    }

    /// Never use the screen buffer as context or select text in scrollback.
    var editableField: AXUIElement? { isTerminal ? nil : element }

    @MainActor
    static func focused() -> Self? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = app.processIdentifier
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.25)
        let element = readElement(kAXFocusedUIElementAttribute, of: application)
        var target = Self(
            pid: pid, bundleIdentifier: app.bundleIdentifier,
            role: element.flatMap(readRole), element: element)
        if target.editableField == nil {
            target.window = readElement(kAXFocusedWindowAttribute, of: application)
        }
        return target
    }

    private static func readRole(of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value) == .success
        else { return nil }
        return value as? String
    }

    private static func readElement(_ attribute: String, of app: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(app, attribute as CFString, &value) == .success,
            let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        let element = value as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.25)
        return element
    }
}
