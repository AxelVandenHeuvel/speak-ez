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
            let url = URL(string: "speakez://\(command.rawValue)")!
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

    /// Live preview check without a microphone:
    /// `speakEZ --preview-demo file.wav` waits 3 s (focus a text field),
    /// then feeds the file through the live preview in half-second steps as
    /// if it were being spoken, drawing ghost text at the cursor of the
    /// frontmost app. Prints the caret it found and each preview.
    @MainActor static func runPreviewDemoIfRequested() {
        let arguments = CommandLine.arguments
        guard let flagIndex = arguments.firstIndex(of: "--preview-demo"),
            flagIndex + 1 < arguments.count
        else { return }
        let url = URL(fileURLWithPath: arguments[flagIndex + 1])

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                let service = TranscriptionService { _ in }
                await service.warmUp()
                let samples = try AudioConverter().resampleAudioFile(url)
                try await Task.sleep(for: .seconds(3))

                print("ACCESSIBILITY TRUSTED: \(AXIsProcessTrusted())")
                let ghost = GhostTextPanel()
                let overlay = RecordingOverlayPanel()
                if let caret = await CaretLocator.locate() {
                    print("CARET: \(caret.rect) left=\(String(describing: caret.textLeft)) right=\(String(describing: caret.textRight))")
                    ghost.attach(to: caret)
                } else {
                    print("CARET: not found, using the capsule")
                    overlay.show(.recording)
                }

                let rules = RulesRefiner()
                let step = 8_000  // 0.5 s at 16 kHz
                let window = Int(LivePreview.audioWindowSeconds * 16_000)
                var end = step
                while end <= samples.count + step {
                    let upTo = min(end, samples.count)
                    let start = max(0, upTo - window)
                    let segment = AudioSegment(
                        samples: Array(samples[start..<upTo]), sampleRate: 16_000)
                    let passStart = Date()
                    if let heard = await service.preview([segment]) {
                        let text = LivePreview.previewText(
                            heard: heard, audioWasTrimmed: start > 0, rules: rules)
                        if ghost.isAttached {
                            ghost.show(LivePreview.displayText(text, audioWasTrimmed: start > 0))
                        } else {
                            overlay.model.preview = LivePreview.displayText(
                                text, audioWasTrimmed: start > 0, maxCharacters: 80)
                            overlay.refreshLayout()
                        }
                        print(String(format: "%.1fs (pass %.0f ms): %@",
                            Double(upTo) / 16_000, Date().timeIntervalSince(passStart) * 1000, text))
                    }
                    try await Task.sleep(for: .milliseconds(500))
                    end += step
                }
                // Save what is on screen so the look can be checked without
                // screen recording permission: each visible window as a PNG
                // plus its frame (AppKit coordinates).
                if let directory = ProcessInfo.processInfo.environment["SPEAKEZ_DEMO_SNAPSHOT_DIR"] {
                    for (index, window) in app.windows.enumerated() where window.isVisible {
                        guard let view = window.contentView,
                            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
                        else { continue }
                        view.cacheDisplay(in: view.bounds, to: rep)
                        let path = "\(directory)/window\(index).png"
                        try rep.representation(using: .png, properties: [:])?
                            .write(to: URL(fileURLWithPath: path))
                        print("SNAPSHOT: \(path) frame=\(window.frame) scale=\(window.backingScaleFactor)")
                    }
                }
                try await Task.sleep(for: .seconds(2))
                exit(0)
            } catch {
                FileHandle.standardError.write("preview demo failed: \(error)\n".data(using: .utf8)!)
                exit(1)
            }
        }
        app.run()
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
            let terms = VocabularyStore.standard().loadVocabulary().filter(\.enabled).map(\.text)
            if let polished = await AIRefiner.refine(
                text, vocabulary: terms, applyCorrections: true)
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
