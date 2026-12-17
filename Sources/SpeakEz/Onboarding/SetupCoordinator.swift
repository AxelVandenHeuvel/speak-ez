import AppKit
import SpeakEzKit
import SwiftUI

/// Keeps permission requests user-initiated and lets the model download in
/// parallel. A system-requested relaunch resumes setup at the same point.
@MainActor
final class SetupCoordinator: NSObject, NSWindowDelegate {
    private let controller: DictationController
    private let permissions = PermissionsManager()
    private let settings = AppSettings.shared
    private let model = SetupModel()
    private let resumeKey = "setupInProgress"
    private var window: NSWindow?
    private var permissionTimer: Timer?

    var state: SetupState { model.state }

    init(controller: DictationController) {
        self.controller = controller
    }

    func start() {
        controller.onModelStatus = { [weak self] status in
            self?.model.state.speech = status
        }
        controller.destination = { [weak self] in
            guard let self else { return .disabled }
            if window?.isKeyWindow == true {
                guard model.showingPractice, state.canPractice else { return .disabled }
                return .practice(model.practice)
            }
            guard state.has(.microphone), state.has(.accessibility) else { return .disabled }
            return .focusedField
        }
        controller.start()
        refreshPermissions()
        NSLog(
            "Permissions at launch: mic=%d input=%d ax=%d",
            state.has(.microphone) ? 1 : 0, state.has(.inputMonitoring) ? 1 : 0,
            state.has(.accessibility) ? 1 : 0)
        if state.shouldOpenOnLaunch(resuming: UserDefaults.standard.bool(forKey: resumeKey)) {
            show()
        }
    }

    func show() {
        if window == nil {
            let view = SetupView(model: model) { [weak self] action in
                self?.handle(action)
            }
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: SetupView.windowSize),
                styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            let hosting = NSHostingView(rootView: view)
            hosting.sizingOptions = []
            window.contentView = hosting
            window.title = "Set up speakEZ"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        refreshPermissions()
        // macOS can quit and reopen the app while granting Input Monitoring.
        // A manual visit by an existing user should not opt them in again.
        if !state.permissionsReady || !state.hotkeyActive {
            UserDefaults.standard.set(true, forKey: resumeKey)
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        controller.cancelPractice()
        model.practice.clear()
        model.showingPractice = false
        UserDefaults.standard.removeObject(forKey: resumeKey)
        window = nil
        refreshPermissions()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        !model.repairing
    }

    func windowDidBecomeKey(_ notification: Notification) {
        refreshPermissions()
    }

    private func handle(_ action: SetupAction) {
        switch action {
        case .request(let permission):
            if model.settingsLinks.contains(permission) {
                permissions.openSettings(for: permission)
                return
            }
            model.requesting = permission
            Task {
                await permissions.request(permission)
                model.requesting = nil
                model.settingsLinks.insert(permission)
                refreshPermissions()
            }
        case .retryModel:
            controller.retryModel()
        case .relaunch:
            relaunch()
        case .repairAccess:
            Task { await repairAccess() }
        case .close:
            window?.close()
        }
    }

    private func repairAccess() async {
        guard let window, !model.repairing, model.requesting == nil else { return }
        refreshPermissions()
        let requested = state.repairablePermissions
        guard !requested.isEmpty else { return }

        let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "speakEZ"
        let names = requested.map(\.rawValue).joined(separator: " and ")
        let alert = NSAlert()
        alert.messageText = "Repair access for \(appName)?"
        alert.informativeText = """
            macOS may still be using permissions from an older copy.

            Reset \(names) for \(appName) only. When Setup reopens, choose Allow and approve access in System Settings.
            """
        alert.addButton(withTitle: "Reset and Relaunch").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return }

        model.repairing = true
        defer { model.repairing = false }
        var failed: [SetupState.Permission] = []
        var didReset = false
        for permission in requested {
            // Grants may have arrived while the sheet was open.
            refreshPermissions()
            guard !state.has(permission) else { continue }
            if await permissions.resetAccess(for: permission) {
                model.settingsLinks.remove(permission)
                didReset = true
            } else {
                failed.append(permission)
            }
        }

        if !failed.isEmpty {
            let help = NSAlert()
            help.messageText = "Finish repairing access in System Settings"
            let panes = failed.map(\.rawValue).joined(separator: " and ")
            help.informativeText = """
                In Privacy & Security, open \(panes). Select the old \(appName) entry and click the minus button to remove it. Then add the current copy with the plus button and turn on access.
                """
            help.addButton(withTitle: didReset ? "Relaunch speakEZ" : "OK")
            _ = await help.beginSheetModal(for: window)
        }
        if didReset { relaunch() }
    }

    func refreshPermissions() {
        model.trigger = settings.trigger.displayName
        model.toggle = settings.triggerMode == .toggle
        let granted = permissions.granted
        model.settingsLinks.formUnion(permissions.denied)
        if !controller.hotkeyActive && (granted.contains(.inputMonitoring)
            || granted.contains(.accessibility))
        {
            _ = controller.startHotkey()
        }
        model.state.granted = granted
        model.state.hotkeyActive = controller.hotkeyActive
        if !state.canPractice && model.showingPractice {
            controller.cancelPractice()
            model.showingPractice = false
        }

        // Poll only while configuring access. A completed installation has
        // no persistent polling, even when running all day in the menu bar.
        if window == nil {
            permissionTimer?.invalidate()
            permissionTimer = nil
        } else if permissionTimer == nil {
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) {
                [weak self] _ in
                Task { @MainActor in self?.refreshPermissions() }
            }
        }
    }

    private func relaunch() {
        // Wait for this instance to quit so open cannot just activate it.
        // Pass the path and PID as data, never as shell source.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", "while kill -0 \"$2\" 2>/dev/null; do /bin/sleep 0.1; done; exec /usr/bin/open \"$1\"",
            "relaunch", Bundle.main.bundlePath, String(ProcessInfo.processInfo.processIdentifier),
        ]
        do {
            try process.run()
            UserDefaults.standard.set(true, forKey: resumeKey)
            NSApp.terminate(nil)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
