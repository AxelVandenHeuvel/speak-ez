import Foundation

/// Decides whether a language model's cleanup of a transcript can be
/// inserted, or whether the caller should keep its rules-refined text.
///
/// The model is told to clean, not rewrite, but small on-device models do
/// not always listen. Observed failures this guards against:
/// - echoing prompt scaffolding ("Transcript:", a list of preferred
///   spellings) as an extra paragraph,
/// - appending vocabulary terms the speaker never said ("... do that? tmux"),
/// - answering or expanding on the dictated text instead of cleaning it,
/// - dropping whole sentences (a dictated question it decided to "handle"),
/// - mangling the user's vocabulary ("herdr" -> "hered"),
/// - quietly dropping a word that carries meaning ("I'll email them tonight
///   instead" -> "I'll email them tonight").
///
/// Rejecting is always safe: the fallback is the deterministic rules output,
/// so every check errs on the side of rejecting.
///
/// The one sanctioned way for words to disappear is a spoken self-correction
/// ("meet at five, no wait, six"). With `allowCorrections`, the words a
/// correction cue can take back (the cue itself and what precedes it in its
/// sentence, see `SpokenCorrections.correctableSpans`) may be dropped on top
/// of the usual tolerance. Words after a cue still have to survive, and
/// without a cue in the input nothing changes.
public enum AIOutputGuard {
    /// Returns the output ready to insert, or nil to fall back.
    /// `vocabulary` is the user's enabled terms (canonical spellings).
    /// `allowCorrections` permits dropping what a spoken correction takes back.
    public static func accept(
        input: String, output: String, vocabulary: [String], allowCorrections: Bool = false
    ) -> String? {
        let candidate = unwrapQuotes(output.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !candidate.isEmpty else { return nil }

        let correctable = allowCorrections ? SpokenCorrections.correctableSpans(in: input) : []

        // A cleanup is roughly the same length as what was said. A
        // correction can legitimately take back most of it ("I think we
        // should ship. Scratch that. Let's wait."), so then only the upper
        // bound applies; the word checks below still pin down what may go.
        let ratio = Double(candidate.count) / Double(max(input.count, 1))
        guard ratio < 1.6, ratio > 0.3 || !correctable.isEmpty else { return nil }

        // Dictation arrives as one block; a cleanup never needs to split it
        // into paragraphs. Extra line breaks are how echoed scaffolding and
        // added commentary show up.
        guard lineBreakCount(candidate) <= lineBreakCount(input) else { return nil }

        // A leading "Label:" the speaker did not say is scaffolding.
        if let label = leadingLabel(candidate), leadingLabel(input) != label {
            return nil
        }

        let inputWords = words(in: input)
        let outputWords = words(in: candidate)

        // The input already has the user's spellings applied, so every
        // vocabulary term must survive exactly: none invented, none mangled.
        // Only a correction may take one back.
        for term in vocabulary {
            let termWords = words(in: term)
            guard !termWords.isEmpty else { continue }
            let said = occurrences(of: termWords, in: inputWords)
            let takeBackable = correctable.reduce(0) { $0 + occurrences(of: termWords, in: $1) }
            let kept = occurrences(of: termWords, in: outputWords)
            guard kept <= said, kept >= said - takeBackable else { return nil }
        }

        // Grammar fixes add or drop a few small words ("a", "it", "and").
        // More than that means the model wrote something of its own, or
        // threw away part of what was said.
        let tolerance = max(3, inputWords.count / 5)
        let dropped = missingWords(of: inputWords, from: outputWords)
        let unexplainedDrops = missingCount(of: dropped, from: correctable.flatMap { $0 })
        guard missingCount(of: outputWords, from: inputWords) <= tolerance,
            unexplainedDrops <= tolerance
        else { return nil }

        // Even a few drops must be the kind a cleanup makes: small grammar
        // words, fillers, or a repeat ("the the") whose word survives.
        // Anything else ("instead", "not", a name) was part of what the
        // speaker meant.
        let takeBackable = correctable.flatMap { $0 }
        let meaningfulDrops = missingWords(of: dropped, from: takeBackable).filter { word in
            !cleanupDroppable.contains(word) && !outputWords.contains(word)
        }
        guard meaningfulDrops.isEmpty else { return nil }

        return candidate
    }

    /// Words a cleanup may drop without changing what was meant: fillers,
    /// hedges, and the small words grammar repair adds and removes.
    /// Negations ("not", "no", "never") are deliberately absent.
    static let cleanupDroppable: Set<String> = [
        // Fillers and hedges.
        "um", "umm", "uh", "uhh", "uhm", "er", "erm", "ah", "eh", "mm", "mhm", "hmm",
        "like", "basically", "actually", "literally", "honestly", "seriously",
        "just", "really", "very", "so", "well", "okay", "ok", "oh", "yeah",
        "right", "anyway", "kind", "sort", "you", "know", "i", "mean", "guess",
        // Grammar words.
        "a", "an", "the", "and", "but", "or", "then", "that", "this", "it",
        "is", "are", "was", "were", "be", "been", "am", "do", "does", "did",
        "have", "has", "had", "will", "would", "to", "of", "for", "in", "on",
        "at", "with", "as", "there",
    ]

    // MARK: - Helpers

    /// Models love wrapping answers in quotes; unwrap if it did.
    private static func unwrapQuotes(_ text: String) -> String {
        for (open, close) in [("\"", "\""), ("“", "”")] {
            if text.hasPrefix(open), text.hasSuffix(close), text.count > 2 {
                return String(text.dropFirst().dropLast())
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return text
    }

    private static func lineBreakCount(_ text: String) -> Int {
        text.filter(\.isNewline).count
    }

    /// The lowercased label when the text opens with one to four words
    /// followed by a colon ("Transcript:", "Cleaned text:"), else nil.
    private static func leadingLabel(_ text: String) -> String? {
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let head = text[..<colon]
        guard !head.contains(where: \.isNewline) else { return nil }
        let labelWords = head.split(whereSeparator: \.isWhitespace)
        guard (1...4).contains(labelWords.count),
            labelWords.allSatisfy({ $0.allSatisfy { $0.isLetter } })
        else { return nil }
        return labelWords.joined(separator: " ").lowercased()
    }

    /// Lowercased words, ignoring punctuation and spacing.
    static func words(in text: String) -> [String] {
        Tokenizer.tokenize(text).compactMap { token in
            if case .word(let word) = token { return word.lowercased() }
            return nil
        }
    }

    /// How many words of `words` (counted with multiplicity) have no
    /// counterpart in `reference`.
    private static func missingCount(of words: [String], from reference: [String]) -> Int {
        missingWords(of: words, from: reference).count
    }

    /// The words of `words` (with multiplicity) that have no counterpart in
    /// `reference`.
    private static func missingWords(of words: [String], from reference: [String]) -> [String] {
        var available: [String: Int] = [:]
        for word in reference { available[word, default: 0] += 1 }
        var missing: [String] = []
        for word in words {
            if let count = available[word], count > 0 {
                available[word] = count - 1
            } else {
                missing.append(word)
            }
        }
        return missing
    }

    private static func occurrences(of needle: [String], in haystack: [String]) -> Int {
        guard needle.count <= haystack.count else { return 0 }
        var count = 0
        for start in 0...(haystack.count - needle.count)
        where Array(haystack[start..<(start + needle.count)]) == needle {
            count += 1
        }
        return count
    }
}
