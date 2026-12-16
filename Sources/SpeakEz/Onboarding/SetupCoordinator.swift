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
        case .close:
            window?.close()
        }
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
        // Pass the bundle path as an argument, even if the install directory
        // contains spaces, quotes or other shell characters.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", "sleep 0.5; /usr/bin/open \"$1\"", "relaunch", Bundle.main.bundlePath,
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
