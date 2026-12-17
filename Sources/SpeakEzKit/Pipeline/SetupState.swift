/// The three permission switches, the actual keyboard listener and the
/// speech model can become ready in any order during first launch.
public struct SetupState: Equatable, Sendable {
    public enum Permission: String, CaseIterable, Sendable {
        case microphone = "Microphone"
        case inputMonitoring = "Input Monitoring"
        case accessibility = "Accessibility"
    }

    public enum SpeechModel: Equatable, Sendable {
        case notLoaded
        case downloading(percent: Int)
        case loading
        case ready
        case failed(String)

        public var canStart: Bool {
            switch self {
            case .notLoaded, .failed: true
            case .downloading, .loading, .ready: false
            }
        }

        /// Ignore late or repeated callbacks from files already transferred.
        public func advancingDownload(to fraction: Double) -> Self {
            guard case .downloading(let previous) = self, fraction.isFinite else { return self }
            let percent = Int(min(1, max(0, fraction)) * 100)
            return percent > previous ? .downloading(percent: percent) : self
        }
    }

    public var granted: Set<Permission> = []
    public var hotkeyActive = false
    public var speech: SpeechModel = .notLoaded

    public init() {}

    public func has(_ permission: Permission) -> Bool {
        // A working event tap is more reliable than the macOS preflight
        // check, especially after signing an upgrade.
        granted.contains(permission) || (permission == .inputMonitoring && hotkeyActive)
    }

    public var permissionsReady: Bool {
        Permission.allCases.allSatisfy(has)
    }

    /// An old signing identity can leave switches on for a different copy.
    /// Never reset the microphone or interrupt a working shortcut.
    public var repairablePermissions: [Permission] {
        [.inputMonitoring, .accessibility].filter { !has($0) }
    }

    public var canPractice: Bool {
        permissionsReady && hotkeyActive && speech == .ready
    }

    /// Older releases have no setup flag. Already configured installations
    /// should launch quietly, even while their cached model is loading.
    public func shouldOpenOnLaunch(resuming: Bool) -> Bool {
        resuming || !permissionsReady || !hotkeyActive
    }
}
