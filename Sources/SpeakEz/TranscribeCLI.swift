import AppKit
import FluidAudio
import Foundation
import SpeakEzKit

/// Headless self-test: `SpeakEz --transcribe file.wav` prints the transcript
/// and timing to stdout and exits. Used by the integration test and for
/// verifying the speech stack without launching the UI.
enum TranscribeCLI {
    /// CLI shorthands for the URL scheme: `speakEZ --toggle` etc. delivers
    /// the command to the running app (launching it if needed) and exits.
    static func runCommandIfRequested() {
        let flags: [String: ExternalCommand] = [
            "--toggle": .toggle, "--start": .start, "--stop": .stop, "--cancel": .cancel,
        ]
        for (flag, command) in flags where CommandLine.arguments.contains(flag) {
            let app = AppIdentity.current ?? .release
            let url = URL(string: "\(app.commandScheme)://\(command.rawValue)")!
            let configuration = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open(url, configuration: configuration) { _, error in
                if let error {
                    FileHandle.standardError.write(
                        "could not deliver \(command.rawValue): \(error)\n".data(using: .utf8)!)
                    exit(1)
                }
                exit(0)
            }
            RunLoop.main.run()
        }
    }

    /// Type-as-you-speak check without a microphone:
    /// `speakEZ --preview-demo file.wav` waits 3 s (focus a text field),
    /// then plays the file through live typing in real time as if it were
    /// being spoken, followed by 5 s of silence with the key still held, and
    /// finishes with the final text as a real dictation would. Prints each
    /// transcription pass and each change typed. `SPEAKEZ_DEMO_HOLD=option` (or `command`) holds that
    /// right-hand key down throughout, like a held trigger key.
    @MainActor static func runPreviewDemoIfRequested() {
        let arguments = CommandLine.arguments
        guard let flagIndex = arguments.firstIndex(of: "--preview-demo"),
            flagIndex + 1 < arguments.count
        else { return }
        let url = URL(fileURLWithPath: arguments[flagIndex + 1])
        let environment = ProcessInfo.processInfo.environment
        let heldKey = environment["SPEAKEZ_DEMO_HOLD"].flatMap(HeldKey.init(rawValue:))

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                let service = TranscriptionService { _ in }
                await service.warmUp()
                let samples = try AudioConverter().resampleAudioFile(url)
                try await Task.sleep(for: .seconds(3))

                // Automated demos can pin input to a disposable app instance.
                // Never send the recording to an unrelated frontmost window.
                let targetPID = environment["SPEAKEZ_DEMO_TARGET_PID"]
                func targetIsFrontmost() -> Bool {
                    guard let targetPID else { return true }
                    guard let pid = pid_t(targetPID) else { return false }
                    return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                }
                guard targetIsFrontmost() else {
                    print("DEMO: expected target is not focused")
                    exit(1)
                }
                print("ACCESSIBILITY TRUSTED: \(AXIsProcessTrusted())")
                // The real trigger monitor watches along: our keystrokes must
                // never look like a shortcut typed during the hold.
                let monitor = HotkeyMonitor()
                monitor.trigger = .rightOption
                monitor.onOtherKeyDuringHold = { print("MONITOR: other key during hold (would cancel)") }
                monitor.onTriggerDown = { print("MONITOR: trigger down") }
                print("MONITOR: \(monitor.start() ? "listening" : "unavailable")")
                if let heldKey {
                    heldKey.post(down: true)
                    try await Task.sleep(for: .milliseconds(100))
                    let flags = CGEventSource.flagsState(.combinedSessionState)
                    print(
                        "HOLDING \(heldKey.rawValue): system sees it held = \(flags.contains(heldKey.flag))")
                }
                let overlay = RecordingOverlayPanel()
                overlay.show(.recording)
                let typer = LiveTyper(readFocus: {
                    guard let focus = TypingTarget.focused(),
                        targetPID == nil || targetPID == String(focus.pid)
                    else { return nil }
                    return focus
                })
                monitor.onEditingInput = { typer.editingInputReceived() }
                print("TYPING: \(typer.begin() ? "started" : "not possible here")")
                print("CONTEXT: \(typer.context)")

                // The recording plays in real time, then 5 s of quiet room
                // noise as if the trigger key were still held.
                var audio = samples
                let quietSeconds = Double(environment["SPEAKEZ_DEMO_QUIET"] ?? "") ?? 5
                audio += (0..<Int(quietSeconds * 16_000)).map { _ in Float.random(in: -0.0005...0.0005) }
                let chunk = 1_600  // 0.1 s, like the recorder's buffers
                let levels = stride(from: 0, to: audio.count, by: chunk).map { start in
                    let end = min(start + chunk, audio.count)
                    return PreviewStream.LevelChunk(
                        end: Double(end) / 16_000,
                        decibels: PreviewStream.decibels(of: audio[start..<end]))
                }

                let rules = RulesRefiner()
                var stream = PreviewStream()
                var shown = ""
                var passes = 0
                let started = Date()
                while true {
                    try await Task.sleep(for: .milliseconds(100))
                    let now = min(Date().timeIntervalSince(started), Double(audio.count) / 16_000)
                    let heardLevels = levels.filter { $0.end <= now }
                    // The capsule's bars follow the audio, as for a microphone.
                    if let latest = heardLevels.last {
                        let level = Float(max(0, min(1, (latest.decibels + 50) / 40)))
                        overlay.model.level = overlay.model.level * 0.6 + level * 0.4
                    }
                    if let pass = stream.nextPass(levels: heardLevels, now: now) {
                        let segment = AudioSegment(
                            samples: Array(audio[Int(pass.from * 16_000)..<Int(pass.to * 16_000)]),
                            sampleRate: 16_000)
                        let passStart = Date()
                        if let heard = await service.preview([segment]) {
                            stream.received(words: heard, for: pass)
                        }
                        passes += 1
                        print(
                            String(
                                format: "%.2fs pass %d %.1f-%.1fs (%.0f ms)",
                                now, passes, pass.from, pass.to,
                                Date().timeIntervalSince(passStart) * 1000))
                    }
                    let text = LivePreview.previewText(heard: stream.text, rules: rules)
                    if text != shown {
                        // Re-press the held key so every edit happens while
                        // the system sees it down.
                        if let heldKey {
                            heldKey.post(down: false)
                            try await Task.sleep(for: .milliseconds(30))
                            heldKey.post(down: true)
                            try await Task.sleep(for: .milliseconds(60))
                            let held = CGEventSource.flagsState(.combinedSessionState)
                                .contains(heldKey.flag)
                            print("  edit with \(heldKey.rawValue) held: \(held)")
                        }
                        if await typer.update(to: text, applyCorrections: true) {
                            shown = text
                            print(String(format: "%.2fs shown: %@", now, text))
                        }
                    }
                    if now >= Double(audio.count) / 16_000 { break }
                }
                print("PASSES: \(passes)")

                // Finish like a real dictation: the full recording, cleaned
                // up, replaces the live text.
                let speechLevels = levels.filter { $0.end <= Double(samples.count) / 16_000 }
                let cuts = PreviewStream.finalCuts(
                    levels: speechLevels, duration: Double(samples.count) / 16_000)
                print("FINAL CUTS: \(cuts.map { String(format: "%.1f", $0) })")
                overlay.show(.processing)
                let ruleRefined = rules.refineSync(
                    try await service.transcribe(
                        [AudioSegment(samples: samples, sampleRate: 16_000)], cuts: cuts))
                var placed = LiveTyping.correctAcross(context: typer.context, dictated: ruleRefined)
                // SPEAKEZ_DEMO_AI=1: the AI cleanup pass, as with AI refinement on.
                if environment["SPEAKEZ_DEMO_AI"] == "1", !placed.dictated.isEmpty {
                    if let polished = await AIRefiner.refine(
                        placed.dictated, vocabulary: [], applyCorrections: true)
                    {
                        print("AI: \(polished)")
                        placed.dictated = polished
                    } else {
                        print("AI: unavailable, keeping the rules cleanup")
                    }
                }
                let revisedAt = Date()
                let outcome = await typer.finish(
                    keptContext: placed.keptContext, final: placed.dictated)
                overlay.hide()
                print("FINAL: \(placed.dictated)")
                print(
                    String(
                        format: "DELIVERY: %@ (%.0f ms)", String(describing: outcome),
                        Date().timeIntervalSince(revisedAt) * 1000))
                if let heldKey {
                    let flags = CGEventSource.flagsState(.combinedSessionState)
                    print("STILL HOLDING \(heldKey.rawValue): \(flags.contains(heldKey.flag))")
                    heldKey.post(down: false)
                }
                try await Task.sleep(for: .seconds(1))
                if targetIsFrontmost() {
                    print("FIELD: \(focusedFieldText() ?? "(unreadable)")")
                }
                exit(0)
            } catch {
                FileHandle.standardError.write("preview demo failed: \(error)\n".data(using: .utf8)!)
                exit(1)
            }
        }
        app.run()
    }

    /// A trigger key the demo can hold down system-wide.
    private enum HeldKey: String {
        case option, command

        var flag: CGEventFlags { self == .option ? .maskAlternate : .maskCommand }

        func post(down: Bool) {
            let source = CGEventSource(stateID: .hidSystemState)
            let keyCode: CGKeyCode = self == .option ? 61 : 54  // the right-hand keys
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down)
            else { return }
            event.type = .flagsChanged
            event.flags = down ? flag : []
            event.post(tap: .cghidEventTap)
        }
    }

    /// The text of the focused field in the frontmost app.
    private static func focusedFieldText() -> String? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            return nil
        }
        let app = AXUIElementCreateApplication(pid)
        var focused: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused)
                == .success, let focused
        else { return nil }
        var value: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(
                focused as! AXUIElement, kAXValueAttribute as CFString, &value) == .success
        else { return nil }
        return value as? String
    }

    /// Headless AI refinement check: `speakEZ --refine "some text"` prints
    /// the polished text, or the reason AI mode is unavailable.
    static func runRefineIfRequested() {
        let arguments = CommandLine.arguments
        guard let flagIndex = arguments.firstIndex(of: "--refine"),
            flagIndex + 1 < arguments.count
        else { return }
        let text = arguments[flagIndex + 1]

        Task {
            if let reason = AIRefiner.unavailabilityReason {
                print("AI UNAVAILABLE: \(reason)")
                exit(1)
            }
            let start = Date()
            let store = VocabularyStore.standard()
            let vocabulary = store.loadVocabulary()
            let terms = vocabulary.filter(\.enabled).map(\.text)
            // As the app does: the rules cleanup first, then the AI.
            let ruleRefined = RulesRefiner(lexicon: store.loadFillers(), vocabulary: vocabulary)
                .refineSync(text)
            print("RULES: \(ruleRefined)")
            if let polished = await AIRefiner.refine(
                ruleRefined, vocabulary: terms, applyCorrections: true)
            {
                print("REFINED: \(polished)")
                FileHandle.standardError.write(
                    String(format: "took %.2fs\n", Date().timeIntervalSince(start))
                        .data(using: .utf8)!)
                exit(0)
            }
            print("AI FELL BACK (timeout or sanity check)")
            exit(2)
        }
        RunLoop.main.run()
    }

    static func runIfRequested() {
        let arguments = CommandLine.arguments
        guard let flagIndex = arguments.firstIndex(of: "--transcribe"),
            flagIndex + 1 < arguments.count
        else { return }
        let url = URL(fileURLWithPath: arguments[flagIndex + 1])

        Task {
            do {
                let loadStart = Date()
                let models = try await AsrModels.downloadAndLoad(version: .v3)
                let manager = AsrManager(config: .default)
                try await manager.loadModels(models)
                let loadSeconds = Date().timeIntervalSince(loadStart)

                let converter = AudioConverter()
                let samples = try converter.resampleAudioFile(url)
                let audioSeconds = Double(samples.count) / 16_000

                let transcribeStart = Date()
                var state = TdtDecoderState.make()
                let result = try await manager.transcribe(samples, decoderState: &state)
                let transcribeSeconds = Date().timeIntervalSince(transcribeStart)

                print("TRANSCRIPT: \(result.text)")
                FileHandle.standardError.write(
                    String(
                        format:
                            "load: %.2fs  audio: %.2fs  transcribe: %.3fs  rtf: %.0fx\n",
                        loadSeconds, audioSeconds, transcribeSeconds,
                        audioSeconds / max(transcribeSeconds, 0.001)
                    ).data(using: .utf8)!)
                exit(0)
            } catch {
                FileHandle.standardError.write(
                    "self-test failed: \(error)\n".data(using: .utf8)!)
                exit(1)
            }
        }
        RunLoop.main.run()
    }
}
