import SpeakEzKit
import SwiftUI

private extension Color {
    static let setupGold = Color(.sRGB, red: 227 / 255, green: 197 / 255, blue: 77 / 255)
    static let setupCaption = Color.primary.opacity(0.74)
}

@MainActor
@Observable
final class SetupModel {
    var state = SetupState()
    var settingsLinks: Set<SetupState.Permission> = []
    var requesting: SetupState.Permission?
    var repairing = false
    var showingPractice = false
    var trigger = "Right Option"
    var toggle = false
    let practice = PracticeField()
}

/// A practice recording has its own destination for its entire lifetime,
/// even when the user switches to another window mid-sentence.
@MainActor
@Observable
final class PracticeField {
    enum Phase { case waiting, listening, processing, finished }
    var text = ""
    var phase = Phase.waiting

    var busy: Bool { phase == .listening || phase == .processing }

    func clear() {
        text = ""
        phase = .waiting
    }
}

enum SetupAction {
    case request(SetupState.Permission)
    case retryModel, relaunch, repairAccess, close
}

struct SetupView: View {
    static let windowSize = NSSize(width: 580, height: 576)
    @Bindable var model: SetupModel
    let perform: (SetupAction) -> Void

    private var state: SetupState { model.state }

    var body: some View {
        VStack(spacing: 0) {
            wordmark
            if model.showingPractice {
                practicePage
            } else {
                accessPage
            }
        }
        .frame(width: Self.windowSize.width, height: Self.windowSize.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .ignoresSafeArea()
    }

    private var wordmark: some View {
        HStack(spacing: 18) {
            stripes
            Text("speak\(Text("EZ").foregroundColor(.setupGold))")
                .foregroundStyle(.white)
                .font(.custom("AvenirNext-Bold", size: 35))
                .tracking(-1.2)
                .accessibilityLabel("speakEZ")
            stripes.scaleEffect(x: -1)
        }
        .padding(.top, 12)
        .frame(maxWidth: .infinity)
        .frame(height: 94)
        .background(Color(white: 0.045))
    }

    private var stripes: some View {
        VStack(alignment: .leading, spacing: 4) {
            Rectangle().frame(width: 32, height: 5)
            Rectangle().frame(width: 44, height: 5)
            Rectangle().frame(width: 32, height: 5)
        }
        .foregroundStyle(Color.setupGold)
        .accessibilityHidden(true)
    }

    private var accessPage: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("Set up dictation", subtitle)
            VStack(spacing: 0) {
                permissionRow(.microphone, icon: "mic", detail: "Record your voice while you dictate.")
                Divider()
                permissionRow(.inputMonitoring, icon: "keyboard", detail: "Listen for your shortcut in any app.")
                Divider()
                permissionRow(.accessibility, icon: "cursorarrow.rays", detail: "Type and revise text at your cursor.")
            }
            .padding(.horizontal, 16)
            .background(.background, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
            speechModel
                .padding(.top, 20)
            Spacer(minLength: 8)
            HStack {
                if model.repairing {
                    ProgressView().controlSize(.small)
                    Text("Repairing access…")
                } else if needsRelaunch && !state.repairablePermissions.isEmpty {
                    Button("Repair access…") { perform(.repairAccess) }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .help("Use this if a switch is already on and relaunching didn’t help.")
                } else {
                    Button(state.canPractice ? "Skip practice" : "Set up later") { perform(.close) }
                }
                Spacer()
                if needsRelaunch {
                    Button("Relaunch speakEZ") { perform(.relaunch) }
                        .buttonStyle(SetupButtonStyle())
                } else {
                    Button("Continue") { model.showingPractice = true }
                        .buttonStyle(SetupButtonStyle())
                        .disabled(!state.canPractice)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .buttonStyle(.plain)
            .disabled(model.requesting != nil || model.repairing)
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 24)
    }

    private var subtitle: String {
        if state.canPractice { return "Everything is ready. Try your shortcut on the next screen." }
        if needsRelaunch {
            if state.repairablePermissions.isEmpty {
                return "Relaunch speakEZ to start listening for your shortcut."
            }
            return "Switches already on? Relaunch speakEZ. If you’ve tried that, repair access."
        }
        if state.permissionsReady { return "You can start dictating once the speech model is ready." }
        return "Enable these permissions to dictate in your Mac apps."
    }

    /// Input Monitoring and Accessibility can require restarting the app
    /// before the OS reports that a permission is in effect.
    private var needsRelaunch: Bool {
        if state.permissionsReady && !state.hotkeyActive { return true }
        return state.repairablePermissions.contains(where: model.settingsLinks.contains)
    }

    private func heading(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 25, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Text(subtitle)
                .font(.system(size: 14))
                .foregroundStyle(Color.setupCaption)
        }
        .padding(.bottom, 20)
    }

    private func permissionRow(
        _ permission: SetupState.Permission, icon: String, detail: String
    ) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(permission.rawValue).font(.system(size: 14, weight: .semibold))
                Text(detail).foregroundStyle(Color.setupCaption)
            }
            Spacer()
            if state.has(permission) {
                ready
            } else if model.requesting == permission {
                ProgressView().controlSize(.small)
            } else {
                let action = model.settingsLinks.contains(permission) ? "Open Settings" : "Allow"
                Button(action) { perform(.request(permission)) }
                    .controlSize(.large)
                    .disabled(model.requesting != nil || model.repairing)
                    .accessibilityLabel("\(action) for \(permission.rawValue)")
            }
        }
        .frame(height: 64)
    }

    private var ready: some View {
        Label {
            Text("Ready")
        } icon: {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        }
        .font(.system(size: 13, weight: .semibold))
    }

    @ViewBuilder private var speechModel: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Speech model").font(.system(size: 14, weight: .semibold))
                Spacer()
                switch state.speech {
                case .notLoaded: Text("Checking…")
                case .downloading(let percent): Text("\(percent)%").monospacedDigit()
                case .loading: Text("Preparing…")
                case .ready: ready
                case .failed: Button("Retry") { perform(.retryModel) }
                }
            }
            switch state.speech {
            case .notLoaded, .loading:
                ProgressView().progressViewStyle(.linear)
                Text("Preparing speech recognition on your Mac.").foregroundStyle(Color.setupCaption)
            case .downloading(let percent):
                ProgressView(value: Double(percent), total: 100)
                    .tint(.setupGold)
                    .accessibilityLabel("Speech model download")
                Text("One-time download of about 1 GB. Your voice stays on your Mac.")
                    .foregroundStyle(Color.setupCaption)
            case .ready:
                Text("Your Mac can now recognize speech offline.").foregroundStyle(Color.setupCaption)
            case .failed(let error):
                Text("Check your internet connection and free disk space, then retry.")
                    .foregroundStyle(Color.setupCaption)
                    .lineLimit(2)
                    .help(error)
            }
        }
    }

    private var practicePage: some View {
        let practice = model.practice
        let instruction =
            model.toggle
            ? "Tap \(model.trigger) to start, then tap it again to stop."
            : "Hold \(model.trigger) while you speak, then let go."
        return VStack(alignment: .leading, spacing: 0) {
            heading("Try your first dictation", instruction)
            Text("Try saying “Let’s meet at five, no wait, six.”")
                .font(.system(size: 15, weight: .medium))
                .padding(.bottom, 10)
            PracticeEditor(practice: practice)
            HStack(spacing: 10) {
                switch practice.phase {
                case .waiting:
                    Text("Practice text stays here and won’t appear in History.")
                case .listening:
                    Label("Listening…", systemImage: "waveform")
                case .processing:
                    Label("Finishing your text…", systemImage: "ellipsis.circle")
                case .finished:
                    Label("Dictation complete", systemImage: "checkmark.circle.fill")
                    Spacer()
                    Button("Clear") { practice.clear() }
                }
            }
            .foregroundStyle(Color.setupCaption)
            .padding(.top, 10)
            Spacer()
            HStack(spacing: 14) {
                Text("EZ")
                    .font(.system(size: 16, weight: .heavy))
                    .padding(.horizontal, 9).padding(.vertical, 7)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Find EZ in your menu bar").font(.system(size: 14, weight: .semibold))
                    Text("Change your shortcut, add vocabulary or open Setup again.")
                        .foregroundStyle(Color.setupCaption)
                }
            }
            .padding(.bottom, 24)
            HStack {
                Button("Back") { model.showingPractice = false }
                    .buttonStyle(.plain)
                Spacer()
                Button("Finish setup") { perform(.close) }
                    .buttonStyle(SetupButtonStyle())
            }
            .disabled(practice.busy)
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 24)
    }
}

private struct PracticeEditor: View {
    @Bindable var practice: PracticeField

    var body: some View {
        TextEditor(text: $practice.text)
            .font(.system(size: 18))
            .scrollContentBackground(.hidden)
            .disabled(practice.busy)
            .overlay(alignment: .topLeading) {
                if practice.text.isEmpty {
                    Text("Your words will appear here")
                        .font(.system(size: 18)).foregroundStyle(Color.setupCaption)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .padding(12)
            .frame(height: 138)
            .background(.background, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
            .accessibilityLabel("Practice dictation")
    }
}

private struct SetupButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .padding(.horizontal, 20)
            .frame(height: 36)
            .foregroundStyle(isEnabled ? Color.black : .secondary)
            .background(
                isEnabled ? Color.setupGold : .secondary.opacity(0.14),
                in: RoundedRectangle(cornerRadius: 9))
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}
