import Foundation

/// How much cleanup gets applied to a raw transcript before insertion.
public enum RefinementLevel: String, Codable, CaseIterable, Sendable {
    /// Insert the transcript exactly as the speech model produced it.
    case off
    /// Instant, deterministic cleanup: fillers, stutters, vocabulary fixes.
    case basic
    /// Basic cleanup plus Apple's on-device foundation model polishing the result.
    case ai

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .basic: return "Basic"
        case .ai: return "AI"
        }
    }
}

public protocol TextRefiner: Sendable {
    func refine(_ text: String) async throws -> String
}

/// Which of the rule-based cleanup passes are enabled. Punctuation seam
/// repair (orphaned commas, double spaces) is not an option: it is part of
/// doing the enabled removals correctly, so it always runs.
public struct RefinementOptions: Codable, Equatable, Sendable {
    public var removeFillers: Bool
    public var collapseStutters: Bool
    public var applyVocabulary: Bool
    public var fixCapitalization: Bool
    /// Spoken self-corrections ("scratch that", "five, no wait, six") edit
    /// the text instead of being typed. In AI mode the model also applies
    /// the open-ended ones rules cannot.
    public var applySpokenCorrections: Bool

    public init(
        removeFillers: Bool = true,
        collapseStutters: Bool = true,
        applyVocabulary: Bool = true,
        fixCapitalization: Bool = true,
        applySpokenCorrections: Bool = true
    ) {
        self.removeFillers = removeFillers
        self.collapseStutters = collapseStutters
        self.applyVocabulary = applyVocabulary
        self.fixCapitalization = fixCapitalization
        self.applySpokenCorrections = applySpokenCorrections
    }

    /// Options saved before a pass existed decode with that pass at its
    /// default, instead of failing and resetting every toggle.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = RefinementOptions()
        func value(_ key: CodingKeys, _ fallback: Bool) throws -> Bool {
            try container.decodeIfPresent(Bool.self, forKey: key) ?? fallback
        }
        removeFillers = try value(.removeFillers, defaults.removeFillers)
        collapseStutters = try value(.collapseStutters, defaults.collapseStutters)
        applyVocabulary = try value(.applyVocabulary, defaults.applyVocabulary)
        fixCapitalization = try value(.fixCapitalization, defaults.fixCapitalization)
        applySpokenCorrections = try value(
            .applySpokenCorrections, defaults.applySpokenCorrections)
    }

    public static let all = RefinementOptions()
}
