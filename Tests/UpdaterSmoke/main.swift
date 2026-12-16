import AppKit
import Sparkle

NSApplication.shared.setActivationPolicy(.prohibited)
let identifier = Bundle.main.bundleIdentifier!
precondition(identifier.hasPrefix("dev.speakez.UpdaterSmoke."))
defer { UserDefaults.standard.removePersistentDomain(forName: identifier) }

let updates = AppUpdates()
updates.start()
let menu = updates.menuItem().submenu!
menu.update()
precondition(menu.items.first?.title == "speakEZ 1.0.0")
precondition(menu.item(withTitle: "View Releases on GitHub…")?.isEnabled == true)
let check = menu.item(withTitle: "Check for Updates…")

switch CommandLine.arguments[1] {
case "local":
    precondition(check == nil && menu.items.count == 2)
case "translocated":
    precondition(
        check == nil && menu.item(withTitle: "Move speakEZ to Applications to update") != nil)
case "installed":
    // Sparkle calls these optional delegate methods via the Objective-C runtime.
    for name in [
        "supportsGentleScheduledUpdateReminders",
        "standardUserDriverShouldHandleShowingScheduledUpdate:andInImmediateFocus:",
        "standardUserDriverWillHandleShowingUpdate:forUpdate:state:",
        "standardUserDriverWillFinishUpdateSession",
    ] {
        precondition(updates.responds(to: NSSelectorFromString(name)), name)
    }

    let controller = check!.target as! SPUStandardUpdaterController
    precondition(check!.isEnabled && !controller.updater.sendsSystemProfile)

    @MainActor func expect(checking: Bool, installing: Bool) {
        let current = updates.menuItem().submenu!
        current.update()
        let checks = current.item(withTitle: "Check Automatically")!
        let install = current.item(withTitle: "Install Automatically")!
        precondition(checks.state == (checking ? .on : .off))
        precondition(install.state == (installing ? .on : .off))
        precondition(install.isEnabled == checking)
        precondition(controller.updater.automaticallyChecksForUpdates == checking)
        precondition(controller.updater.automaticallyDownloadsUpdates == installing)
    }

    @MainActor func toggle(_ title: String) {
        let current = updates.menuItem().submenu!
        current.performActionForItem(at: current.indexOfItem(withTitle: title))
    }

    // Synchronous actions finish before Sparkle's deferred scheduling runs.
    expect(checking: false, installing: false)
    toggle("Check Automatically")
    expect(checking: true, installing: false)
    toggle("Install Automatically")
    expect(checking: true, installing: true)
    toggle("Check Automatically")
    expect(checking: false, installing: false)
    toggle("Check Automatically")
    expect(checking: true, installing: false)
    toggle("Check Automatically")
default:
    fatalError("Unexpected app configuration")
}
print("Updater smoke test passed (\(CommandLine.arguments[1]))")
