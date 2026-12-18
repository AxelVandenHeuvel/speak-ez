import SpeakEzKit
import Testing

@testable import SpeakEz

struct RecordingOverlayTests {
    @Test func rawDictationDismissesTheCapsuleAfterRecording() {
        #expect(OverlayPhase.afterRecording(refinement: .off) == .hidden)
    }

    @Test(arguments: [RefinementLevel.basic, .ai])
    func cleanupKeepsTheProgressIndicator(level: RefinementLevel) {
        #expect(OverlayPhase.afterRecording(refinement: level) == .processing)
    }
}
