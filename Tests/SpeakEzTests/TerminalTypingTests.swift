import ApplicationServices
import Carbon.HIToolbox
import SpeakEzKit
import Testing

@testable import SpeakEz

/// Replay the actual keyboard events into a prompt without posting to the
/// user's session, reading any real fields or touching the pasteboard.
@MainActor
private final class Prompt {
    static func target(
        app: String = "com.mitchellh.ghostty", role: String = kAXTextAreaRole,
        pid: pid_t = 100, pane: pid_t = 101, window: pid_t = 102
    ) -> TypingTarget {
        TypingTarget(
            pid: pid, bundleIdentifier: app, role: role,
            element: AXUIElementCreateApplication(pane), window: AXUIElementCreateApplication(window))
    }

    var focus: TypingTarget? = target()
    var secure = false
    var text = "❯ "
    var pastes = 0
    var deletes = 0

    func makeTyper() -> LiveTyper {
        LiveTyper(
            readFocus: { self.focus }, secureInput: { self.secure },
            postEvent: receive,
            paste: {
                self.pastes += 1
                self.text += $0
                return .inserted
            })
    }

    private func receive(_ event: CGEvent) {
        #expect(event.getIntegerValueField(.eventSourceUserData) == LiveTyper.eventMarker)
        #expect(event.flags.isEmpty)
        guard event.type == .keyDown else { return }
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        if key == kVK_Delete {
            deletes += 1
            #expect(text.count > 2)
            if text.count > 2 { text.removeLast() }
            return
        }
        #expect(key == 0)
        var units = [UniChar](repeating: 0, count: 20)
        var length = 0
        event.keyboardGetUnicodeString(
            maxStringLength: 20, actualStringLength: &length, unicodeString: &units)
        text += String(decoding: units.prefix(length), as: UTF16.self)
    }
}

@MainActor
struct TerminalTypingTests {
    @Test func onlyTerminalSurfacesIgnoreTheReportedCaret() {
        for app in ["com.mitchellh.ghostty", "com.apple.Terminal", "com.googlecode.iterm2"] {
            let terminal = Prompt.target(app: app)
            #expect(terminal.element != nil)
            #expect(terminal.editableField == nil)
            #expect(Prompt.target(app: app, role: kAXTextFieldRole).editableField != nil)
        }
        #expect(Prompt.target(app: "com.google.Chrome").editableField != nil)
    }

    @Test func aGrowingPromptContinuesPastTheFirstTwoWords() async throws {
        let prompt = Prompt()
        let typer = prompt.makeTyper()
        try #require(typer.begin())
        #expect(typer.context.isEmpty)
        var words = "Please"
        for suffix in ["", " check", " the tests", " for the latest changes to the settings panel"] {
            words += suffix
            try #require(await typer.update(to: words, applyCorrections: false))
            #expect(prompt.text == "❯ " + words)
            #expect(typer.isActive)
        }
        let result = await typer.finish(keptContext: "", final: words + " today.", appendOnly: true)
        #expect(result == .inserted)
        #expect(prompt.text == "❯ " + words + " today.")
        #expect(prompt.pastes == 0)
        #expect(prompt.deletes == 0)
    }

    @Test func cleanupRevisesOnlyThisDictationAndNeverSubmits() async throws {
        let prompt = Prompt()
        prompt.text += "Existing draft: "
        let typer = prompt.makeTyper()
        try #require(typer.begin())
        try #require(await typer.update(to: "Check the build", applyCorrections: true))
        let result = await typer.finish(keptContext: "", final: "Check the tests.\nThen report back.")
        #expect(result == .inserted)
        #expect(prompt.text == "❯ Existing draft: Check the tests. Then report back.")
        #expect(prompt.deletes == 5)
        #expect(prompt.pastes == 0)
    }

    @Test func shortPromptsAndConsecutiveHolds() async throws {
        let prompt = Prompt()
        let typer = prompt.makeTyper()
        try #require(typer.begin())
        let first = await typer.finish(keptContext: "", final: "Look\r\nhere.\n")
        #expect(first == .inserted)
        #expect(prompt.pastes == 1)
        try #require(typer.begin())
        try #require(await typer.update(to: "Why", applyCorrections: false))
        let second = await typer.finish(keptContext: "", final: "Why?", appendOnly: true)
        #expect(second == .inserted)
        #expect(prompt.text == "❯ Look here. Why?")
    }

    @Test func changingFocusStopsAllFurtherChanges() async throws {
        for change in [
            { (p: Prompt) in p.focus = Prompt.target(pid: 201) },
            { (p: Prompt) in p.focus = Prompt.target(window: 202) },
            { (p: Prompt) in p.focus = Prompt.target(pane: 203) },
            { (p: Prompt) in p.focus = nil },
        ] {
            let prompt = Prompt()
            let typer = prompt.makeTyper()
            try #require(typer.begin())
            try #require(await typer.update(to: "Read", applyCorrections: false))
            change(prompt)
            #expect(await !typer.update(to: "Read this", applyCorrections: false))
            #expect(!typer.isActive)
            prompt.focus = Prompt.target()
            let result = await typer.finish(keptContext: "", final: "Read this file.")
            #expect(result == .unconfirmed)
            #expect(prompt.text == "❯ Read")
            #expect(prompt.pastes == 0)
        }
    }

    @Test func manualInputPreventsBlindRevisionsEvenOnCancel() async throws {
        let prompt = Prompt()
        let typer = prompt.makeTyper()
        try #require(typer.begin())
        try #require(await typer.update(to: "Review", applyCorrections: true))
        typer.editingInputReceived()
        #expect(!typer.isActive)
        await typer.revert()
        #expect(prompt.text == "❯ Review")
        #expect(prompt.deletes == 0)
    }

    @Test func secureInputBlocksBothPreviewsAndFinalDelivery() async throws {
        let prompt = Prompt()
        let typer = prompt.makeTyper()
        try #require(typer.begin())
        prompt.secure = true
        #expect(await !typer.update(to: "Review", applyCorrections: true))
        let result = await typer.finish(keptContext: "", final: "Review this.")
        #expect(result == .blockedBySecureInput)
        #expect(prompt.text == "❯ ")
        #expect(prompt.pastes == 0)
    }
}
