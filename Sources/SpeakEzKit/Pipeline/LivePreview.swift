import Foundation

/// Pure helpers for the live text typed while the user is still talking.
/// What gets transcribed when is decided by `PreviewStream`; how it lands in
/// the field by `LiveTyping`. It is a preview only: the final text always
/// comes from transcribing the full recording.
public enum LivePreview {
    /// Turns what the preview heard into the text to show: the same rules
    /// cleanup the final text gets (when cleanup is on).
    public static func previewText(heard: String, rules: RulesRefiner?) -> String {
        rules?.refineSync(heard) ?? heard
    }

    /// The text with its first word lowercased, for text that continues a
    /// sentence. Acronyms ("AWS") and "I" are left alone.
    public static func lowercasingSentenceStart(_ text: String) -> String {
        guard let first = text.first, first.isUppercase else { return text }
        let firstWord = text.prefix { !$0.isWhitespace && $0.isLetter }
        guard firstWord.count > 1, firstWord.dropFirst().allSatisfy({ !$0.isUppercase }) else {
            return text
        }
        return first.lowercased() + text.dropFirst()
    }
}
