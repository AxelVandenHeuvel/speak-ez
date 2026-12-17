import AppKit
import ServiceManagement
import SpeakEzKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let updates = AppUpdates()
    private let controller = DictationController()
    private let settings = AppSettings.shared
    private lazy var setup = SetupCoordinator(controller: controller)

    /// Center the visible letters, excluding the font's space for descenders.
    private static let idleIcon: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 16), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let text = NSAttributedString(
                string: "EZ", attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .heavy)])
            let line = CTLineCreateWithAttributedString(text)
            let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            context.textPosition = CGPoint(x: rect.midX - ink.midX, y: rect.midY - ink.midY)
            CTLineDraw(line, context)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "speakEZ"
        return image
    }()

    /// speakez://toggle, start, stop, cancel: dictation for Raycast,
    /// Shortcuts, Stream Decks, and scripts.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard let command = ExternalCommand(url: url, app: AppIdentity.current ?? .release)
            else { continue }
            controller.handleExternal(command)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        setIdleIcon()
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updates.start()

        controller.onStateChange = { [weak self] state in
            switch state {
            case .idle: self?.setIdleIcon()
            case .recording: self?.setIcon("record.circle.fill")
            case .processing: self?.setIcon("ellipsis.circle")
            case .inserting: self?.setIcon("text.cursor")
            }
        }
        setup.start()
    }

    @objc private func showSetup() {
        setup.show()
    }

    private func setIdleIcon() {
        statusItem.button?.image = Self.idleIcon
    }

    private func setIcon(_ symbolName: String) {
        statusItem.button?.image = NSImage(
            systemSymbolName: symbolName, accessibilityDescription: "speakEZ")
    }

    // MARK: - Menu

    /// The menu is rebuilt every time it opens so statuses are always fresh.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        setup.refreshPermissions()
        let verb = settings.triggerMode == .toggle ? "Tap" : "Hold"
        if setup.state.permissionsReady && setup.state.hotkeyActive {
            menu.addItem(disabledItem("\(verb) \(settings.trigger.displayName) to dictate"))
        } else {
            menu.addItem(disabledItem("Finish setup to dictate"))
        }
        if let modelStatusTitle {
            menu.addItem(disabledItem(modelStatusTitle))
        }
        let setupItem = NSMenuItem(title: "Setup…", action: #selector(showSetup), keyEquivalent: "")
        setupItem.target = self
        menu.addItem(withIcon(setupItem, "checklist"))

        menu.addItem(.separator())
        menu.addItem(withIcon(historyMenuItem(), "clock.arrow.circlepath"))

        menu.addItem(.separator())
        menu.addItem(withIcon(refinementMenuItem(), "wand.and.stars"))
        menu.addItem(withIcon(triggerMenuItem(), "keyboard"))
        menu.addItem(withIcon(vocabularyMenuItem(), "character.book.closed"))
        let typingItem = NSMenuItem(
            title: "Type as You Speak", action: #selector(toggleTypeAsYouSpeak),
            keyEquivalent: "")
        typingItem.target = self
        menu.addItem(
            withIcon(typingItem, settings.typeAsYouSpeak ? "checkmark.circle.fill" : "circle"))

        menu.addItem(.separator())
        // State is conveyed by the icon, not a checkmark: a lone checkable
        // item gets indented past its stateless neighbors otherwise.
        let loginEnabled = SMAppService.mainApp.status == .enabled
        let loginItem = NSMenuItem(
            title: "Launch at Login", action: #selector(toggleLaunchAtLogin),
            keyEquivalent: "")
        loginItem.target = self
        menu.addItem(withIcon(loginItem, loginEnabled ? "checkmark.circle.fill" : "circle"))

        menu.addItem(withIcon(updates.menuItem(), "arrow.triangle.2.circlepath"))
        let quitItem = NSMenuItem(
            title: "Quit speakEZ", action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q")
        menu.addItem(withIcon(quitItem, "power"))
    }

    /// Uniform leading icons keep every top-level row flush-aligned.
    private func withIcon(_ item: NSMenuItem, _ symbolName: String) -> NSMenuItem {
        item.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        return item
    }

    private func refinementMenuItem() -> NSMenuItem {
        let refinementMenu = NSMenu()
        for level in RefinementLevel.allCases {
            let item = NSMenuItem(
                title: refinementTitle(level),
                action: #selector(selectRefinement(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = level.rawValue
            item.state = settings.refinementLevel == level ? .on : .off
            refinementMenu.addItem(item)
        }

        // Individual cleanup passes, so users can keep e.g. filler removal
        // while dropping capitalization fixes for lowercase-style chats.
        refinementMenu.addItem(.sectionHeader(title: "Cleanup Includes"))
        let options = settings.refinementOptions
        let toggles: [(String, String, Bool)] = [
            ("Remove Filler Words", "removeFillers", options.removeFillers),
            ("Collapse Stutters", "collapseStutters", options.collapseStutters),
            ("Apply Vocabulary", "applyVocabulary", options.applyVocabulary),
            ("Fix Capitalization", "fixCapitalization", options.fixCapitalization),
            (
                "Apply Spoken Corrections", "applySpokenCorrections",
                options.applySpokenCorrections
            ),
        ]
        for (title, key, enabled) in toggles {
            let item = NSMenuItem(
                title: title, action: #selector(toggleRefinementOption(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = key
            item.state = enabled ? .on : .off
            // The passes only run when refinement is on at all.
            item.isEnabled = settings.refinementLevel != .off
            refinementMenu.addItem(item)
        }
        refinementMenu.autoenablesItems = false

        let root = NSMenuItem(title: "Refinement", action: nil, keyEquivalent: "")
        root.submenu = refinementMenu
        return root
    }

    @objc private func toggleRefinementOption(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        var options = settings.refinementOptions
        switch key {
        case "removeFillers": options.removeFillers.toggle()
        case "collapseStutters": options.collapseStutters.toggle()
        case "applyVocabulary": options.applyVocabulary.toggle()
        case "fixCapitalization": options.fixCapitalization.toggle()
        case "applySpokenCorrections": options.applySpokenCorrections.toggle()
        default: return
        }
        settings.refinementOptions = options
    }

    /// One combined Trigger submenu: mode section on top, key section below.
    private func triggerMenuItem() -> NSMenuItem {
        let triggerMenu = NSMenu()

        triggerMenu.addItem(.sectionHeader(title: "Mode"))
        for mode in TriggerInterpreter.Mode.allCases {
            let item = NSMenuItem(
                title: mode.displayName,
                action: #selector(selectTriggerMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = settings.triggerMode == mode ? .on : .off
            triggerMenu.addItem(item)
        }

        triggerMenu.addItem(.sectionHeader(title: "Key"))
        for (index, preset) in TriggerSpec.presets.enumerated() {
            let item = NSMenuItem(
                title: preset.displayName,
                action: #selector(selectPresetTrigger(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = settings.trigger == preset ? .on : .off
            triggerMenu.addItem(item)
        }
        if !TriggerSpec.presets.contains(settings.trigger) {
            let custom = NSMenuItem(
                title: "Custom: \(settings.trigger.displayName)", action: nil, keyEquivalent: "")
            custom.state = .on
            triggerMenu.addItem(custom)
        }
        let recordItem = NSMenuItem(
            title: "Set Custom Trigger Key…",
            action: #selector(recordCustomTrigger), keyEquivalent: "")
        recordItem.target = self
        triggerMenu.addItem(recordItem)

        let root = NSMenuItem(title: "Trigger", action: nil, keyEquivalent: "")
        root.submenu = triggerMenu
        return root
    }

    private func vocabularyMenuItem() -> NSMenuItem {
        let vocabMenu = NSMenu()

        let addTermItem = NSMenuItem(
            title: "Add Term…", action: #selector(addVocabularyTerm), keyEquivalent: "")
        addTermItem.target = self
        vocabMenu.addItem(addTermItem)

        vocabMenu.addItem(.separator())
        let vocabItem = NSMenuItem(
            title: "Edit Vocabulary File…", action: #selector(editVocabulary), keyEquivalent: "")
        vocabItem.target = self
        vocabMenu.addItem(vocabItem)

        let fillersItem = NSMenuItem(
            title: "Edit Filler Words…", action: #selector(editFillers), keyEquivalent: "")
        fillersItem.target = self
        vocabMenu.addItem(fillersItem)

        let root = NSMenuItem(title: "Vocabulary", action: nil, keyEquivalent: "")
        root.submenu = vocabMenu
        return root
    }

    /// The History submenu: last few dictations, each expandable to compare
    /// what was heard with the final text, with copy actions for both.
    private func historyMenuItem() -> NSMenuItem {
        let records = HistoryStore.standard().load()
        let historyMenu = NSMenu()

        if records.isEmpty {
            historyMenu.addItem(disabledItem("No dictations yet"))
        }
        for record in records.prefix(8) {
            let entry = NSMenuItem(
                title: truncated(record.inserted, to: 44), action: nil, keyEquivalent: "")
            let detail = NSMenu()

            let copyInserted = NSMenuItem(
                title: "Copy Final Text", action: #selector(copyHistoryText(_:)),
                keyEquivalent: "")
            copyInserted.target = self
            copyInserted.representedObject = record.inserted
            detail.addItem(copyInserted)

            let copyRaw = NSMenuItem(
                title: "Copy Raw Transcript", action: #selector(copyHistoryText(_:)),
                keyEquivalent: "")
            copyRaw.target = self
            copyRaw.representedObject = record.raw
            detail.addItem(copyRaw)

            detail.addItem(.separator())
            detail.addItem(disabledItem("Heard: \(truncated(record.raw, to: 60))"))
            if record.raw != record.inserted {
                detail.addItem(disabledItem("Final: \(truncated(record.inserted, to: 60))"))
            }

            entry.submenu = detail
            historyMenu.addItem(entry)
        }

        if !records.isEmpty {
            historyMenu.addItem(.separator())
            let clear = NSMenuItem(
                title: "Clear History", action: #selector(clearHistory), keyEquivalent: "")
            clear.target = self
            historyMenu.addItem(clear)
        }

        let root = NSMenuItem(title: "History", action: nil, keyEquivalent: "")
        root.submenu = historyMenu
        return root
    }

    private func truncated(_ text: String, to limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit - 1)) + "…"
    }

    private var modelStatusTitle: String? {
        switch setup.state.speech {
        case .notLoaded, .loading: "Preparing speech model…"
        case .downloading(let percent): "Downloading speech model (\(percent)%)"
        case .ready: nil
        case .failed: "Open Setup to retry the speech model"
        }
    }

    private func refinementTitle(_ level: RefinementLevel) -> String {
        if level == .ai, let reason = AIRefiner.unavailabilityReason {
            return "\(level.displayName) (\(reason))"
        }
        return level.displayName
    }

    private func disabledItem(_ title: String) -> NSMenuItem {
        NSMenuItem(title: title, action: nil, keyEquivalent: "")
    }

    // MARK: - Actions

    @objc private func selectRefinement(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
            let level = RefinementLevel(rawValue: raw)
        else { return }
        settings.refinementLevel = level
        if level == .ai {
            AIRefiner.prewarm()
        }
    }

    @objc private func selectPresetTrigger(_ sender: NSMenuItem) {
        guard TriggerSpec.presets.indices.contains(sender.tag) else { return }
        controller.applyTrigger(TriggerSpec.presets[sender.tag])
    }

    @objc private func recordCustomTrigger() {
        controller.captureTrigger { [weak self] spec in
            guard let self, let spec else { return }
            self.controller.applyTrigger(spec)
            if !spec.isRecommendable {
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.messageText = "Heads up: \(spec.displayName) keeps its normal action"
                alert.informativeText =
                    "speakEZ listens without blocking keys, so pressing "
                    + "\(spec.displayName) will still do what it usually does "
                    + "while also triggering dictation. Modifier keys or F13 to F19 "
                    + "make cleaner triggers."
                alert.runModal()
            }
        }
    }

    @objc private func selectTriggerMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
            let mode = TriggerInterpreter.Mode(rawValue: raw)
        else { return }
        controller.applyTriggerMode(mode)
    }

    @objc private func addVocabularyTerm() {
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.messageText = "Add Vocabulary Term"
        alert.informativeText =
            "The exact spelling to insert, and optionally the things the "
            + "transcriber mishears for it, separated by commas."
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")

        let termField = NSTextField(frame: NSRect(x: 0, y: 34, width: 260, height: 24))
        termField.placeholderString = "Term, e.g. tmux"
        let aliasField = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        aliasField.placeholderString = "Sound-alikes, e.g. tea mux, teemux"
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 58))
        accessory.addSubview(termField)
        accessory.addSubview(aliasField)
        alert.accessoryView = accessory
        alert.window.initialFirstResponder = termField

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let term = termField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return }
        let aliases = aliasField.stringValue
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        let store = VocabularyStore.standard()
        var terms = store.loadVocabulary()
        if let existing = terms.firstIndex(where: {
            $0.text.lowercased() == term.lowercased()
        }) {
            // Merge new aliases into the existing entry.
            let merged = Set(terms[existing].aliases + aliases)
            terms[existing] = VocabTerm(
                text: terms[existing].text, aliases: merged.sorted(), enabled: true)
        } else {
            terms.append(VocabTerm(text: term, aliases: aliases, enabled: true))
        }
        do {
            try store.saveVocabulary(terms)
        } catch {
            let failure = NSAlert()
            failure.messageText = "Could not save the vocabulary"
            failure.informativeText = error.localizedDescription
            failure.runModal()
        }
    }

    @objc private func editVocabulary() {
        let store = VocabularyStore.standard()
        if !FileManager.default.fileExists(atPath: store.vocabularyURL.path) {
            // Seed with an example so the JSON format is self-explanatory.
            try? store.saveVocabulary([
                VocabTerm(text: "tmux", aliases: ["tea mux"], enabled: true)
            ])
        }
        NSWorkspace.shared.open(store.vocabularyURL)
    }

    @objc private func copyHistoryText(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc private func clearHistory() {
        try? HistoryStore.standard().clear()
    }

    @objc private func editFillers() {
        let store = VocabularyStore.standard()
        if !FileManager.default.fileExists(atPath: store.fillersURL.path) {
            try? store.saveFillers(.standard)
        }
        NSWorkspace.shared.open(store.fillersURL)
    }

    @objc private func toggleTypeAsYouSpeak() {
        settings.typeAsYouSpeak.toggle()
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("Launch at login toggle failed: %@", error.localizedDescription)
        }
    }
}
