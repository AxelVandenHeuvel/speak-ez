import SpeakEzKit
import Testing

struct SetupStateTests {
    @Test func repairOnlyTargetsUnrecognizedKeyboardAndTypingAccess() {
        var setup = SetupState()
        setup.granted = [.microphone]
        setup.speech = .ready
        #expect(setup.repairablePermissions == [.inputMonitoring, .accessibility])
        #expect(!setup.canPractice)

        setup.granted.insert(.accessibility)
        #expect(setup.repairablePermissions == [.inputMonitoring])
        setup.hotkeyActive = true
        #expect(setup.repairablePermissions.isEmpty)
        #expect(setup.canPractice)

        setup.granted.removeAll()
        #expect(setup.repairablePermissions == [.accessibility])
        #expect(!setup.canPractice)
        setup.granted.insert(.accessibility)
        #expect(setup.repairablePermissions.isEmpty)
        #expect(!setup.canPractice)
    }

    @Test func resetsAlwaysNameOneServiceAndTheCurrentApp() {
        #expect(AppIdentity(rawValue: "") == nil)
        #expect(AppIdentity(rawValue: "unrelated.app") == nil)
        for (app, id) in [
            (AppIdentity.release, "dev.speakez.SpeakEz"),
            (.development, "dev.speakez.SpeakEz.dev"),
        ] {
            #expect(app.resetArguments(for: .microphone) == nil)
            #expect(app.resetArguments(for: .inputMonitoring) == ["reset", "ListenEvent", id])
            #expect(app.resetArguments(for: .accessibility) == ["reset", "Accessibility", id])
        }
    }

    @Test func configuringAnExistingInstallDoesNotInterruptStartup() {
        var setup = SetupState()
        setup.granted = Set(SetupState.Permission.allCases)
        setup.hotkeyActive = true
        setup.speech = .loading
        #expect(!setup.shouldOpenOnLaunch(resuming: false))
        #expect(setup.shouldOpenOnLaunch(resuming: true))
        #expect(!setup.canPractice)
        setup.speech = .ready
        #expect(setup.canPractice)
    }

    @Test func anActiveListenerWinsOverStaleInputMonitoringStatus() {
        var setup = SetupState()
        setup.granted = [.microphone, .accessibility]
        setup.speech = .ready
        #expect(setup.shouldOpenOnLaunch(resuming: false))
        #expect(!setup.canPractice)
        setup.hotkeyActive = true
        #expect(setup.canPractice)
        setup.granted.remove(.accessibility)
        #expect(!setup.canPractice)
        setup.granted = [.accessibility]
        #expect(!setup.canPractice)
    }

    @Test func permissionSwitchesAloneDoNotProveTheTriggerWorks() {
        var setup = SetupState()
        setup.granted = Set(SetupState.Permission.allCases)
        setup.speech = .ready
        #expect(setup.permissionsReady)
        #expect(setup.repairablePermissions.isEmpty)
        #expect(setup.shouldOpenOnLaunch(resuming: false))
        #expect(!setup.canPractice)
    }

    @Test func delayedProgressNeverRewindsOrOverwritesTheResult() {
        typealias Model = SetupState.SpeechModel
        let initial = Model.downloading(percent: 0)
        let half = initial.advancingDownload(to: 0.5)
        #expect(half == .downloading(percent: 50))
        #expect(half.advancingDownload(to: 0.25) == half)
        #expect(half.advancingDownload(to: .infinity) == half)
        #expect(half.advancingDownload(to: 1.2) == .downloading(percent: 100))
        for status in [Model.loading, .ready, .failed("offline")] {
            #expect(status.advancingDownload(to: 1) == status)
        }
    }

    @Test func onlyNewAndFailedDownloadsCanStart() {
        typealias Model = SetupState.SpeechModel
        #expect(Model.notLoaded.canStart)
        #expect(Model.failed("offline").canStart)
        #expect(!Model.downloading(percent: 10).canStart)
        #expect(!Model.loading.canStart)
        #expect(!Model.ready.canStart)
    }
}
