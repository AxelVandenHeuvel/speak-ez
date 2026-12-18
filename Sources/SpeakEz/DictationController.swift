import AppKit
import Foundation
import SpeakEzKit

/// Wires the hotkey, recorder, overlay, transcription, refinement, and
/// insertion together, driven by the pure `DictationStateMachine`.
@MainActor
final class DictationController {
    static let maxRecordingDuration: TimeInterval = 5 * 60

    private var machine = DictationStateMachine()
    private let hotkey = HotkeyMonitor()
    private let recorder = AudioRecorder()
    private let overlay = RecordingOverlayPanel()
    private let liveTyper = LiveTyper()
    private(set) var transcription: TranscriptionService!

    /// Reflects state changes in the menu-bar icon.
    var onStateChange: ((DictationState) -> Void)?
    /// Latest model status, for the menu.
    var onModelStatus: ((TranscriptionService.Status) -> Void)?

    enum Destination {
        case focusedField
        case practice(PracticeField)
        case disabled
    }

    /// Resolve just once on key-down. Practice never uses the pasteboard,
    /// changes another app's text, or creates a history record.
    var destination: () -> Destination = { .focusedField }
    private var practice: PracticeField?

    private let settings = AppSettings.shared
    private let store = VocabularyStore.standard()
    private let history = HistoryStore.standard()

    private var interpreter = TriggerInterpreter()
    private var recordingStartedAt: Date?
    /// Never opt an in-progress recording into cleanup. Turning it off
    /// takes effect immediately, including while the model is running.
    private var refinement: RefinementLevel = .off
    private var fixCapitalization: Bool {
        refinement != .off && settings.refinementOptions.fixCapitalization
    }

    private var maxDurationTimer: Timer?
    private var pipelineTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    /// Only a raw preview can be finalized without rewriting earlier words.
    private var rawPreview = PreviewStream()
    private var pendingTranscript: String = ""
    /// The part of the text before the cursor that survives spoken
    /// corrections reaching back into it ("Wait, scratch that.").
    private var pendingKeptContext: String?
    /// What the speech model heard, before any refinement, for the history.
    private var pendingRawTranscript: String = ""

    /// Capture continues this long after release, because people let go of
    /// the key on the last syllable and clip their own final word.
    private static let releaseGrace: Duration = .milliseconds(250)

    /// Sets up everything except the keyboard tap. Call once at launch.
    func start() {
        hotkey.trigger = settings.trigger
        interpreter.mode = settings.triggerMode
        if settings.refinementLevel == .ai {
            AIRefiner.prewarm()
        }
        transcription = TranscriptionService { [weak self] status in
            self?.onModelStatus?(status)
        }
        retryModel()

        recorder.onLevel = { [weak self] level in
            guard let self, self.overlay.model.phase == .recording else { return }
            // Light smoothing so the meter does not flicker.
            let smoothed = self.overlay.model.level * 0.6 + level * 0.4
            self.overlay.model.level = smoothed
        }

        recorder.onFailure = { [weak self] _ in
            guard let self, machine.state == .recording else { return }
            // The mic died mid-recording and could not be revived. Keep what
            // was captured instead of throwing the user's words away: this
            // behaves exactly like the recording ending at that moment.
            NSLog("DictationController: mic died mid-recording, transcribing what we have")
            self.handle(.maxDurationReached)
        }

        hotkey.onEditingInput = { [weak self] in
            self?.liveTyper.editingInputReceived()
        }
        hotkey.onTriggerDown = { [weak self] in
            guard let self else { return }
            let elapsed =
                machine.state == .recording
                ? recordingStartedAt.map { -$0.timeIntervalSinceNow } : nil
            self.apply(self.interpreter.keyDown(recordingFor: elapsed))
        }
        hotkey.onTriggerUp = { [weak self] heldFor in
            guard let self else { return }
            let action = self.interpreter.keyUp(heldFor: heldFor)
            self.apply(action)
            // A quick tap that left the recording running: tell the user how
            // to end it.
            if action == .none, machine.state == .recording {
                overlay.model.hint = "Tap \(settings.trigger.displayName) to stop"
                overlay.refreshLayout()
            }
        }
        hotkey.onEscape = { [weak self] in
            guard let self else { return }
            guard machine.state != .idle else {
                liveTyper.editingInputReceived()
                return
            }
            self.handle(.escapePressed)
        }
        hotkey.onOtherKeyDuringHold = { [weak self] in
            // Trigger was part of a shortcut, not a dictation hold.
            self?.handle(.escapePressed)
        }

        // Note: no AVAudioEngine prewarm here. A bare `engine.prepare()` on
        // an engine with no tap installed hangs the main thread on macOS 26,
        // and the real spin-up on first recording costs only ~100 ms.
    }

    func retryModel() {
        Task { [transcription] in
            await transcription?.warmUp()
        }
    }

    func cancelPractice() {
        if practice != nil { handle(.escapePressed) }
    }

    /// Tries to install the keyboard tap. False means Input Monitoring is
    /// not granted yet; safe to call again later.
    func startHotkey() -> Bool {
        hotkey.start()
    }

    /// Whether the keyboard tap is live (dictation can actually trigger).
    var hotkeyActive: Bool { hotkey.isRunning }

    private func apply(_ action: TriggerInterpreter.Action) {
        switch action {
        case .begin:
            handle(.triggerPressed)
        case .end(let heldFor):
            handle(.triggerReleased(heldFor: heldFor))
        case .none:
            break
        }
    }

    private func handle(_ event: DictationEvent) {
        if event == .triggerPressed && machine.state == .idle {
            switch destination() {
            case .disabled: return
            case .practice(let field): practice = field
            case .focusedField: practice = nil
            }
        }
        let commands = machine.handle(event)
        onStateChange?(machine.state)
        for command in commands {
            execute(command)
        }
    }

    private func execute(_ command: DictationCommand) {
        switch command {
        case .startRecording:
            do {
                refinement = settings.refinementLevel
                recordingStartedAt = Date()
                try recorder.start()
                overlay.show(.recording)
                startMaxDurationTimer()
                // Read the field before anything is typed: spacing after the
                // previous dictation and corrections reaching into it need it.
                // (Not while the previous dictation is still being revised.)
                if let practice {
                    practice.clear()
                    practice.phase = .listening
                } else if !liveTyper.busy {
                    liveTyper.begin()
                }
                startLivePreview()
            } catch {
                NSLog("DictationController: mic start failed: %@", "\(error)")
                handle(.failed(reason: "Mic unavailable. Check Sound → Input."))
            }

        case .stopRecordingThenTranscribe:
            stopMaxDurationTimer()
            let preview = rawPreview
            stopLivePreview()
            if refinement == .off { overlay.hide() }
            let heldSeconds = recordingStartedAt.map { -$0.timeIntervalSinceNow } ?? 0
            recordingStartedAt = nil
            pipelineTask = Task { [weak self] in
                // Let the mic run a beat longer so the final word survives.
                try? await Task.sleep(for: Self.releaseGrace)
                guard let self, !Task.isCancelled else { return }
                let segments = self.recorder.stop()
                let timeline = self.recorder.levelTimeline()
                guard !segments.isEmpty else {
                    NSLog("DictationController: no microphone buffers in %.1fs", heldSeconds)
                    self.handle(.failed(reason: "No mic audio. Check Sound → Input."))
                    return
                }
                // Holding the key without saying anything: the model would
                // invent words for the room noise.
                guard !preview.text.isEmpty || PreviewStream.containsSpeech(timeline.levels) else {
                    NSLog("DictationController: no speech in %.1fs, nothing to insert", heldSeconds)
                    self.handle(.failed(reason: "Didn't catch anything"))
                    return
                }
                self.practice?.phase = .processing
                if self.overlay.model.phase == .recording {
                    self.overlay.show(.afterRecording(refinement: self.refinement))
                }
                // If captured audio is much shorter than the hold, capture
                // died somewhere; this line is the tell in bug reports.
                NSLog(
                    "DictationController: held %.1fs, captured %.1fs in %d segment(s) at %@ Hz",
                    heldSeconds, timeline.captured, segments.count,
                    segments.map { String(format: "%.0f", $0.sampleRate) }.joined(separator: ", "))
                await self.runTranscription(segments, timeline: timeline, preview: preview)
            }

        case .refineTranscript:
            pipelineTask = Task { [weak self] in
                await self?.runRefinement()
            }

        case .insertText:
            deliver(pendingTranscript)

        case .discardRecording:
            stopMaxDurationTimer()
            stopLivePreview()
            revertLiveTyping()
            recordingStartedAt = nil
            recorder.discard()
            overlay.hide()

        case .abortProcessing:
            stopLivePreview()
            revertLiveTyping()
            pipelineTask?.cancel()
            pipelineTask = nil
            // Stop synchronously. A cancelled grace-period task may wake up
            // after the next press and must never discard that recording.
            recorder.discard()
            overlay.hide()

        case .reportError(let message):
            stopMaxDurationTimer()
            stopLivePreview()
            revertLiveTyping()
            recordingStartedAt = nil
            recorder.discard()
            pipelineTask?.cancel()
            pipelineTask = nil
            flashError(message)
        }
    }

    // MARK: - Pipeline steps

    private func runTranscription(
        _ segments: [AudioSegment],
        timeline: (levels: [PreviewStream.LevelChunk], captured: Double),
        preview: PreviewStream
    ) async {
        do {
            let text: String
            switch preview.rawCompletion(levels: timeline.levels, duration: timeline.captured) {
            case .complete(let confirmed):
                text = confirmed
            case .tail(let pass):
                let audio = AudioSegment.slice(segments, from: pass.from, to: pass.to)
                let heard = await transcription.preview(audio)
                text = preview.appendingTail(heard ?? [], for: pass)
            case .fullRecording:
                // Short holds, dictation without a preview, and cleanup modes
                // still need the full recording, split at pauses for long holds.
                let cuts = PreviewStream.finalCuts(
                    levels: timeline.levels, duration: timeline.captured)
                text = try await transcription.transcribe(
                    segments, cuts: cuts, fixCapitalization: fixCapitalization)
            }
            guard !Task.isCancelled, machine.state == .processing else { return }
            if text.isEmpty {
                handle(.failed(reason: "Didn't catch anything"))
                return
            }
            pendingTranscript = text
            pendingRawTranscript = text
            handle(.transcriptReady(refinement: refinement))
        } catch {
            guard !Task.isCancelled else { return }
            handle(.failed(reason: error.localizedDescription))
        }
    }

    private func runRefinement() async {
        guard !Task.isCancelled, machine.state == .processing else { return }
        if refinement != .off {
            let vocabulary = store.loadVocabulary()
            let rules = RulesRefiner(
                lexicon: store.loadFillers(), vocabulary: vocabulary,
                options: settings.refinementOptions)
            var ruleRefined = rules.refineSync(pendingTranscript)
            // "Wait, scratch that." at the start reaches into the text that
            // was already there, before the AI pass sees the dictation alone.
            if practice == nil, settings.refinementOptions.applySpokenCorrections, liveTyper.isActive {
                let placed = LiveTyping.correctAcross(
                    context: liveTyper.context, dictated: ruleRefined)
                pendingKeptContext = placed.keptContext
                ruleRefined = placed.dictated
            }
            pendingTranscript = ruleRefined

            if refinement == .ai, !ruleRefined.isEmpty {
                let terms = vocabulary.filter(\.enabled).map(\.text)
                if let polished = await AIRefiner.refine(
                    ruleRefined, vocabulary: terms,
                    applyCorrections: settings.refinementOptions.applySpokenCorrections),
                    refinement == .ai
                {
                    guard !Task.isCancelled, machine.state == .processing else { return }
                    // The model never sees the vocabulary, so re-apply it to
                    // restore canonical spellings the model may have altered.
                    pendingTranscript =
                        settings.refinementOptions.applyVocabulary
                        ? RulesRefiner.vocabularyOnly(vocabulary).refineSync(polished)
                        : polished
                }
            }
        }
        guard !Task.isCancelled, machine.state == .processing else { return }
        if refinement == .off {
            pendingTranscript = pendingRawTranscript
            pendingKeptContext = nil
        }
        handle(.refinementFinished)
    }

    func applyRefinement(_ level: RefinementLevel) {
        settings.refinementLevel = level
        if level == .ai { AIRefiner.prewarm() }
        if level == .off || (level == .basic && refinement == .ai) {
            refinement = level
        }
        if level == .off, overlay.model.phase == .processing {
            overlay.hide()
        }
    }

    /// Called when the user changes the trigger key in the menu or settings.
    func applyTrigger(_ spec: TriggerSpec) {
        settings.trigger = spec
        hotkey.trigger = spec
    }

    func applyTriggerMode(_ mode: TriggerInterpreter.Mode) {
        settings.triggerMode = mode
        interpreter.mode = mode
    }

    /// Handles a command arriving from outside (speakez:// URL or CLI).
    /// External recordings behave like tap-to-toggle: nothing is held, so
    /// they end via another command, the trigger key in toggle mode, or Esc.
    func handleExternal(_ command: ExternalCommand) {
        switch command {
        case .toggle:
            machine.state == .recording ? externalStop() : externalStart()
        case .start:
            externalStart()
        case .stop:
            externalStop()
        case .cancel:
            if machine.state != .idle {
                handle(.escapePressed)
            }
        }
    }

    private func externalStart() {
        guard machine.state == .idle else { return }
        handle(.triggerPressed)
    }

    private func externalStop() {
        guard machine.state == .recording else { return }
        let elapsed = recordingStartedAt.map { -$0.timeIntervalSinceNow } ?? 1
        handle(.triggerReleased(heldFor: elapsed))
    }

    /// Shows a prompt and reports the next key the user presses.
    /// The completion receives nil if the user cancelled with Esc.
    func captureTrigger(completion: @escaping (TriggerSpec?) -> Void) {
        overlay.show(
            .prompt(
                "Press one key, or a two-key combo (like ⌃S), to use as the trigger. Esc cancels."
            ))
        hotkey.captureHandler = { [weak self] spec in
            self?.overlay.hide()
            completion(spec)
        }
    }

    private func deliver(_ text: String) {
        stopLivePreview()
        if let practice {
            practice.text = text
            practice.phase = .finished
            self.practice = nil
            pendingTranscript = ""
            pendingRawTranscript = ""
            overlay.hide()
            handle(.insertionFinished)
            return
        }
        let keptContext = pendingKeptContext ?? liveTyper.context
        pendingKeptContext = nil
        pendingTranscript = ""
        pipelineTask = Task { [weak self] in
            guard let self else { return }
            // A detached field may already contain the preview. Always let
            // the same session decide whether any insertion is still safe.
            let outcome = await self.liveTyper.finish(
                keptContext: keptContext, final: text, fixCapitalization: self.fixCapitalization,
                appendOnly: self.refinement == .off)
            self.overlay.hide()
            switch outcome {
            case .inserted, .unconfirmed:
                do {
                    try self.history.append(
                        DictationRecord(raw: self.pendingRawTranscript, inserted: text, date: Date()))
                    if outcome == .unconfirmed {
                        self.overlay.show(.prompt("Final text saved in History"))
                        self.hideOverlaySoon()
                    }
                } catch {
                    if outcome == .unconfirmed { self.flashError("Couldn’t save the final text") }
                }
            case .blockedBySecureInput:
                self.flashError("Can't dictate into a password field")
            }
            self.handle(.insertionFinished)
        }
    }

    // MARK: - Live preview

    /// While recording, transcribes what is being said (see `PreviewStream`)
    /// and types it into the field as it goes, so the field grows and wraps
    /// as it will with the final text. Keep the timing of confirmed raw
    /// words so releasing the trigger only adds the missing ending.
    private func startLivePreview() {
        stopLivePreview()
        guard settings.typeAsYouSpeak, practice != nil || liveTyper.isActive else { return }
        let raw = refinement == .off
        let options = settings.refinementOptions
        let rules =
            refinement == .off
            ? nil
            : RulesRefiner(
                lexicon: store.loadFillers(), vocabulary: store.loadVocabulary(),
                options: options)

        previewTask = Task { [weak self] in
            var stream = PreviewStream()
            var applied = ""
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !Task.isCancelled, self.machine.state == .recording,
                    self.practice != nil || self.liveTyper.isActive
                else { return }

                let timeline = self.recorder.levelTimeline()
                let pass = stream.nextPass(levels: timeline.levels, now: timeline.captured)
                if let pass {
                    let audio = self.recorder.audio(from: pass.from, to: pass.to)
                    guard let heard = await self.transcription.preview(audio),
                        !Task.isCancelled, self.machine.state == .recording
                    else { continue }
                    stream.received(words: heard, for: pass, fixCapitalization: self.fixCapitalization)
                }
                // Capture the last actual pass, even if the editor hasn't
                // caught up yet. An idle tick can reset the stream's window
                // and discard an unconfirmed word we may need on release.
                if raw, pass != nil || stream.text != self.rawPreview.text {
                    self.rawPreview = stream
                }
                // A busy editor may skip a change. Retry the latest text even
                // during a pause, without resending anything already typed.
                guard stream.text != applied else { continue }
                let cleanup = self.refinement != .off
                let text = LivePreview.previewText(heard: stream.text, rules: cleanup ? rules : nil)
                if let practice = self.practice {
                    practice.text = text
                    applied = stream.text
                } else if await self.liveTyper.update(
                    to: text, applyCorrections: cleanup && options.applySpokenCorrections,
                    fixCapitalization: self.fixCapitalization)
                {
                    applied = stream.text
                }
            }
        }
    }

    private func stopLivePreview() {
        previewTask?.cancel()
        previewTask = nil
        rawPreview = PreviewStream()
    }

    /// Takes live-typed text back out (dictation cancelled or empty),
    /// restoring any earlier text a live correction had removed.
    private func revertLiveTyping() {
        pendingKeptContext = nil
        if let practice {
            practice.clear()
            self.practice = nil
            pendingTranscript = ""
            pendingRawTranscript = ""
        } else {
            Task { [liveTyper] in await liveTyper.revert() }
        }
    }

    // MARK: - Helpers

    private func flashError(_ message: String) {
        if message.isEmpty {
            overlay.hide()
            return
        }
        overlay.show(.error(message))
        hideOverlaySoon()
    }

    private func hideOverlaySoon() {
        let phaseWhenScheduled = overlay.model.phase
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, self.overlay.model.phase == phaseWhenScheduled else { return }
            self.overlay.hide()
        }
    }

    // MARK: - 5 minute cap

    private func startMaxDurationTimer() {
        maxDurationTimer = Timer.scheduledTimer(
            withTimeInterval: Self.maxRecordingDuration, repeats: false
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handle(.maxDurationReached)
            }
        }
    }

    private func stopMaxDurationTimer() {
        maxDurationTimer?.invalidate()
        maxDurationTimer = nil
    }
}
