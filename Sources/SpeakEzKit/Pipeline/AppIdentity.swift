import Foundation

/// Local and distributed copies must never share macOS privacy records
/// or compete to handle the same shortcut URL.
public enum AppIdentity: String, Sendable {
    case release = "dev.speakez.SpeakEz"
    case development = "dev.speakez.SpeakEz.dev"

    public static var current: Self? {
        Bundle.main.bundleIdentifier.flatMap(Self.init(rawValue:))
    }

    public var commandScheme: String {
        switch self {
        case .release: "speakez"
        case .development: "speakez-dev"
        }
    }

    public func resetArguments(for permission: SetupState.Permission) -> [String]? {
        switch permission {
        case .inputMonitoring: ["reset", "ListenEvent", rawValue]
        case .accessibility: ["reset", "Accessibility", rawValue]
        case .microphone: nil
        }
    }
}
