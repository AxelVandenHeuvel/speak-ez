import AppKit
import Sparkle

/// Keeps a single Sparkle controller alive for the lifetime of the menu bar app.
@MainActor
final class AppUpdates: NSObject, @preconcurrency SPUStandardUserDriverDelegate {
    private var controller: SPUStandardUpdaterController?
    private var updateAvailable = false
    private let configured = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil

    func start() {
        // Source builds omit the feed, so even a user who opted in on a release
        // can edit and run a local build without Sparkle replacing it.
        guard controller == nil, configured else { return }
        let url = Bundle.main.bundleURL
        let volume = try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey])
        guard volume?.volumeIsReadOnly == false, !url.pathComponents.contains("AppTranslocation")
        else { return }
        controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
    }

    func menuItem() -> NSMenuItem {
        let title = updateAvailable ? "Update Available" : "Updates"
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu()
        item.submenu = menu
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
            as? String
        {
            menu.addItem(.sectionHeader(title: "speakEZ \(version)"))
        }

        if let controller {
            let check = menu.addItem(
                withTitle: updateAvailable ? "View Update…" : "Check for Updates…",
                action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                keyEquivalent: "")
            check.target = controller
            menu.addItem(.separator())

            let updater = controller.updater
            let checks = menu.addItem(
                withTitle: "Check Automatically", action: #selector(toggleChecks), keyEquivalent: ""
            )
            checks.target = self
            checks.state = updater.automaticallyChecksForUpdates ? .on : .off

            let install = menu.addItem(
                withTitle: "Install Automatically",
                action: updater.allowsAutomaticUpdates ? #selector(toggleInstallation) : nil,
                keyEquivalent: "")
            install.target = self
            install.state = updater.automaticallyDownloadsUpdates ? .on : .off
            menu.addItem(.separator())
        } else if configured {
            menu.addItem(
                withTitle: "Move speakEZ to Applications to update", action: nil, keyEquivalent: "")
        }

        menu.addItem(
            withTitle: "View Releases on GitHub…", action: #selector(showReleases),
            keyEquivalent: ""
        ).target = self
        return item
    }

    @objc private func toggleChecks() {
        guard let updater = controller?.updater else { return }
        if updater.automaticallyChecksForUpdates {
            updater.automaticallyDownloadsUpdates = false
        }
        updater.automaticallyChecksForUpdates.toggle()
    }

    @objc private func toggleInstallation() {
        guard let updater = controller?.updater, updater.allowsAutomaticUpdates else { return }
        updater.automaticallyDownloadsUpdates.toggle()
    }

    @objc private func showReleases() {
        NSWorkspace.shared.open(
            URL(string: "https://github.com/AxelVandenHeuvel/speak-ez/releases")!)
    }

    // Scheduled checks must never take keyboard focus away from a dictation.
    // The menu opens Sparkle's standard install, remind, and skip controls.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool { false }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
    ) {
        updateAvailable = !handleShowingUpdate
    }

    func standardUserDriverWillFinishUpdateSession() {
        updateAvailable = false
    }
}
