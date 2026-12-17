import AVFoundation
import AppKit
import ApplicationServices
import Foundation
import IOKit.hid
import SpeakEzKit

/// Checks and requests the three permissions the app cannot work without.
@MainActor
final class PermissionsManager {
    var microphoneGranted: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    /// Needed for the listen-only keyboard event tap.
    var inputMonitoringGranted: Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    /// Needed to post the synthetic Cmd+V that inserts text.
    var accessibilityGranted: Bool {
        AXIsProcessTrusted()
    }

    var granted: Set<SetupState.Permission> {
        var granted: Set<SetupState.Permission> = []
        if microphoneGranted { granted.insert(.microphone) }
        if inputMonitoringGranted { granted.insert(.inputMonitoring) }
        if accessibilityGranted { granted.insert(.accessibility) }
        return granted
    }

    /// macOS only presents the microphone prompt once. A denied switch
    /// must be changed by the user in System Settings.
    var denied: Set<SetupState.Permission> {
        var denied: Set<SetupState.Permission> = []
        if AVCaptureDevice.authorizationStatus(for: .audio) == .denied {
            denied.insert(.microphone)
        }
        if IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeDenied {
            denied.insert(.inputMonitoring)
        }
        return denied
    }

    func request(_ permission: SetupState.Permission) async {
        switch permission {
        case .microphone:
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .inputMonitoring:
            IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        case .accessibility:
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
    }

    /// Forget only this copy's saved decision. macOS still requires the
    /// user to grant access again. Never invoke tccutil without a bundle ID.
    func resetAccess(for permission: SetupState.Permission) async -> Bool {
        guard let arguments = AppIdentity.current?.resetArguments(for: permission)
        else { return false }

        return await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            process.arguments = arguments
            do {
                try process.run()
                process.waitUntilExit()
                return process.terminationReason == .exit && process.terminationStatus == 0
            } catch {
                return false
            }
        }.value
    }

    func openSettings(for permission: SetupState.Permission) {
        let anchor = switch permission {
        case .microphone: "Privacy_Microphone"
        case .inputMonitoring: "Privacy_ListenEvent"
        case .accessibility: "Privacy_Accessibility"
        }
        let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
        NSWorkspace.shared.open(url)
    }
}
