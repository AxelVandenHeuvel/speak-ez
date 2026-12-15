import Foundation

/// Breaks run-on dictated sentences into readable ones.
///
/// Speech models punctuate by pauses, so someone who chains thoughts with
/// "and" and "so" without stopping gets one 100-word sentence. Finding where
/// a new thought begins takes a language model, but small on-device models
/// asked to punctuate either change nothing or rewrite the words. So the
/// model is only asked to list the sentences it sees; this type reads where
/// they start and places the breaks itself, in the speaker's exact words,
/// and only as many as the sentence needs:
/// - every piece keeps at least `minimumPiece` words,
/// - pieces stay near `targetLength` words,
/// - a break never lands before a word that cannot start a sentence
///   ("because", "which", "like", "showing", ...),
/// - a leading "and" of a new sentence is dropped ("and currently I" ->
///   "Currently I"); nothing else is added, removed or reordered.
public enum RunOnSplitter {
    /// Sentences with more words than this are worth splitting.
    public static let longSentence = 35
    static let targetLength = 30
    static let minimumPiece = 7

    /// The sentences of `text` long enough to split, in text order.
    public static func longSentences(in text: String) -> [Range<String.Index>] {
        sentenceRanges(in: text).filter { range in
            AIOutputGuard.words(in: String(text[range])).count > longSentence
        }
    }

    /// `text` with each long sentence replaced by its split version.
    /// `splits` holds, per range from `longSentences(in:)`, the model's
    /// sentences for it (or nil to leave it alone).
    public static func applying(
        _ splits: [(range: Range<String.Index>, modelSentences: [String]?)], to text: String
    ) -> String {
        var result = text
        // From the end, so earlier ranges stay valid.
        for (range, sentences) in splits.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            guard let sentences else { continue }
            result.replaceSubrange(range, with: split(String(text[range]), at: sentences))
        }
        return result
    }

    /// `sentence` with breaks where `modelSentences` says new thoughts
    /// start, within the limits above. Returns `sentence` unchanged when
    /// no break qualifies.
    public static func split(_ sentence: String, at modelSentences: [String]) -> String {
        var tokens = Tokenizer.tokenize(sentence)
        let wordTokens = tokens.indices.filter {
            if case .word = tokens[$0] { return true }
            return false
        }
        let keys = wordTokens.map { key(tokens[$0].text) }
        let starts = candidateStarts(keys: keys, modelSentences: modelSentences)
        let breaks = chosenBreaks(keys: keys, candidates: starts)
        guard !breaks.isEmpty else { return sentence }

        // Rewrite from the end so earlier token indices stay valid.
        for wordIndex in breaks.reversed() {
            let start = wordTokens[wordIndex]
            if keys[wordIndex] == "and", wordIndex + 1 < keys.count {
                // "and currently" -> "currently": drop the "and", any comma
                // after it, and the space.
                tokens.removeSubrange(start..<wordTokens[wordIndex + 1])
            }
            capitalizeWord(at: start, in: &tokens)
            // Whatever separated it from the previous word becomes ". ".
            let previousWord = wordTokens[wordIndex - 1]
            tokens.replaceSubrange(
                (previousWord + 1)..<start, with: [.punctuation("."), .whitespace(" ")])
        }
        return tokens.map(\.text).joined()
    }

    // MARK: - Finding where the model's sentences start

    /// Words that start clauses which cannot stand as a sentence.
    private static let dependentStarters: Set<String> = [
        "because", "which", "who", "whom", "whose", "that", "like", "since", "while",
        "although", "though", "whereas", "unless", "until", "than", "to", "in", "for", "of",
        "with", "by", "as", "or", "nor", "from", "about", "into", "at", "on",
    ]

    private static let joiningWords: Set<String> = ["and", "so", "but", "or", "then"]

    /// Words that cannot end a sentence: what follows them completes them
    /// ("stand out, like maybe ...", "the case, which I guess ...").
    private static let continuingEnders: Set<String> = [
        "like", "which", "who", "whom", "whose", "that", "the", "a", "an", "to", "of", "and",
        "but", "or", "so", "because", "with", "for", "in", "on", "at", "from", "into", "about",
        "by", "as", "than", "if", "my", "your", "our", "their", "his", "her", "its", "i", "we",
        "you", "they", "is", "are", "was", "were", "be", "am", "some", "any", "very", "really",
        "just", "since", "while", "when", "where", "then",
    ]

    /// Word indices where the model's sentences (after its first) begin in
    /// the original words. The model may drop or swap the joining word ("and
    /// I want" -> "I want", "so if" -> "but if"), so a sentence is located
    /// by its next words, and a dropped "and" before it is taken along.
    static func candidateStarts(keys: [String], modelSentences: [String]) -> [Int] {
        var result: [Int] = []
        var cursor = 1
        for sentence in modelSentences.dropFirst() {
            let modelKeys = AIOutputGuard.words(in: sentence).map(key).filter { !$0.isEmpty }
            guard !modelKeys.isEmpty else { continue }
            guard var start = locate(modelKeys, in: keys, from: cursor) else { continue }
            if start > 1, keys[start - 1] == "and", !result.contains(start - 1) {
                start -= 1
            }
            guard start >= cursor else { continue }
            result.append(start)
            cursor = start + 1
        }
        return result
    }

    /// Where `modelKeys` begins in `keys`, at or after `cursor`: its first
    /// words matching exactly, or its first word swapped or dropped.
    private static func locate(_ modelKeys: [String], in keys: [String], from cursor: Int) -> Int? {
        let probe = min(3, modelKeys.count)
        func matches(_ needle: ArraySlice<String>, at position: Int) -> Bool {
            guard position >= 0, position + needle.count <= keys.count else { return false }
            return Array(keys[position..<(position + needle.count)]) == Array(needle)
        }
        guard cursor < keys.count else { return nil }
        for position in cursor..<keys.count {
            if matches(modelKeys[0..<probe], at: position) { return position }
        }
        // The model changed the first word: match the rest, one word later.
        if modelKeys.count > 2 {
            let rest = modelKeys[1..<min(4, modelKeys.count)]
            for position in cursor..<keys.count where matches(rest, at: position + 1) {
                if joiningWords.contains(keys[position]) { return position }
            }
            // Or dropped it: match the rest where the original has a joining
            // word in front.
            for position in cursor..<keys.count where matches(rest, at: position) {
                if position > 0, joiningWords.contains(keys[position - 1]) { return position - 1 }
            }
        }
        return nil
    }

    // MARK: - Choosing breaks

    /// The breaks to make: as few as keep pieces near `targetLength`, each
    /// piece at least `minimumPiece` words, never before a dependent clause.
    static func chosenBreaks(keys: [String], candidates: [Int]) -> [Int] {
        let usable = candidates.filter { start in
            guard start >= minimumPiece, keys.count - start >= minimumPiece,
                !continuingEnders.contains(keys[start - 1])
            else { return false }
            let first = keys[start] == "and" && start + 1 < keys.count ? keys[start + 1] : keys[start]
            if dependentStarters.contains(first) { return false }
            // "showing that", "being": participles continue the sentence.
            if first.count >= 5, first.hasSuffix("ing") { return false }
            return true
        }
        var breaks: [Int] = []
        var pieceStart = 0
        while keys.count - pieceStart > targetLength {
            let options = usable.filter { $0 >= pieceStart + minimumPiece }
            guard !options.isEmpty else { break }
            let within = options.filter { $0 - pieceStart <= targetLength }
            let chosen = within.last ?? options[0]
            breaks.append(chosen)
            pieceStart = chosen
        }
        return breaks
    }

    // MARK: - Helpers

    private static func key(_ word: String) -> String {
        word.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "'" }
    }

    private static func capitalizeWord(at index: Int, in tokens: inout [Token]) {
        guard case .word(let word) = tokens[index], let first = word.first else { return }
        tokens[index] = .word(first.uppercased() + String(word.dropFirst()))
    }

    /// Ranges of the sentences in `text`: runs ending in . ! or ? followed
    /// by whitespace or the end, or at a line break.
    private static func sentenceRanges(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var start = text.startIndex
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            let endsSentence =
                ".!?".contains(character) && (next == text.endIndex || text[next].isWhitespace)
            if endsSentence || character.isNewline {
                let end = character.isNewline ? index : next
                if start < end { ranges.append(start..<end) }
                start = next
                while start < text.endIndex, text[start].isWhitespace, !text[start].isNewline {
                    start = text.index(after: start)
                }
                index = start
                continue
            }
            index = next
        }
        if start < text.endIndex { ranges.append(start..<text.endIndex) }
        return ranges
    }
}
