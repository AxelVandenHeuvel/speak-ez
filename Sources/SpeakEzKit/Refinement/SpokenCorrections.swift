import Foundation

/// Applies the speaker's own spoken corrections to a transcript, so the text
/// reflects what they meant instead of containing the correction phrase.
///
/// Two kinds are handled within one recording (and explicit commands can
/// also reach text that was already there, see `applyAcross`):
///
/// 1. Explicit editing commands, which delete what came before them:
///    - "scratch that" / "delete that": the sentence said just before
///      (or, mid-sentence, the sentence so far),
///    - "delete that last sentence" / "delete the last sentence": the same,
///    - "delete the last word" / "delete the last three words": that many words.
///    A command only counts when it stands on its own: followed by
///    punctuation or the end of the text, and for the bare "scratch that" /
///    "delete that" also preceded by a clause boundary (optionally with a
///    lead-in like "actually" or "no"). "The cat will scratch that." is prose.
///
/// 2. Inline replacements of a like-for-like value: "five, no wait, six",
///    "Monday, I mean Tuesday", "at five, sorry, at six". Rules cannot tell
///    what an arbitrary correction replaces, so this only fires when the
///    words right after the cue line up with the words right before it and
///    every difference is between two values of the same kind (numbers,
///    weekdays, months, relative days). "There was no wait at the clinic"
///    and "the red one, no, the blue one" are left alone; the AI pass
///    handles the open-ended cases.
enum SpokenCorrections {
    static func apply(_ tokens: [Token]) -> [Token] {
        var tokens = tokens
        // Each edit changes what later commands refer to, so apply one at a
        // time, left to right, until nothing matches.
        while let edit = applyFirstCommand(tokens, from: 0) { tokens = edit.tokens }
        while let edited = applyFirstReplacement(tokens) { tokens = edited }
        return tokens
    }

    /// Applies explicit commands in a new dictation that reach back into
    /// `context`, the text that was already in the field before the cursor
    /// ("Wait, scratch that." right after an earlier dictation). Commands
    /// already in the context are never acted on: it is only reached into.
    /// Returns how much of the context survives (always a prefix of it) and
    /// what is left of the dictation, or nil when nothing reached back.
    static func applyAcross(context: String, dictated: String)
        -> (keptContext: String, dictated: String)?
    {
        let dictated = dictated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !context.isEmpty, !dictated.isEmpty else { return nil }
        let separator = context.last?.isWhitespace == true ? "" : " "
        var boundary = Tokenizer.tokenize(context + separator).count
        var tokens = Tokenizer.tokenize(context + separator + dictated)
        var keptContextTokens: Int?
        while let edit = applyFirstCommand(tokens, from: boundary) {
            tokens = edit.tokens
            if edit.removed.lowerBound < boundary {
                let removedBefore = min(edit.removed.upperBound, boundary) - edit.removed.lowerBound
                boundary -= removedBefore
                keptContextTokens = min(keptContextTokens ?? .max, edit.removed.lowerBound)
            }
        }
        guard let keptContextTokens else { return nil }
        var kept = Tokenizer.join(Array(tokens[..<keptContextTokens]))
        let rest = Tokenizer.join(Array(tokens[boundary...]))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Punctuation left over ("on." after deleting "Friday") attaches to
        // the word before it.
        if let first = rest.first, first.isPunctuation {
            while kept.last?.isWhitespace == true { kept.removeLast() }
        }
        return (String(context.prefix(kept.count)), rest)
    }

    // MARK: - Explicit commands

    private enum Scope {
        /// Back to the start of the sentence that ends right before the command.
        case sentence
        case words(Int)
    }

    private struct Command {
        let words: [String]
        let scope: Scope
        /// Bare "scratch that" / "delete that" are also ordinary English, so
        /// they need a clause boundary in front of them.
        let needsBoundaryBefore: Bool
    }

    private static let commands: [Command] = {
        var result: [Command] = []
        let counts = [
            ("two", 2), ("three", 3), ("four", 4), ("five", 5),
            ("2", 2), ("3", 3), ("4", 4), ("5", 5),
        ]
        for verb in ["scratch", "delete"] {
            for article in [["that"], ["the"], []] {
                result.append(
                    Command(
                        words: [verb] + article + ["last", "sentence"], scope: .sentence,
                        needsBoundaryBefore: false))
                result.append(
                    Command(
                        words: [verb] + article + ["last", "word"], scope: .words(1),
                        needsBoundaryBefore: false))
                for (word, count) in counts {
                    result.append(
                        Command(
                            words: [verb] + article + ["last", word, "words"],
                            scope: .words(count), needsBoundaryBefore: false))
                }
            }
            result.append(
                Command(words: [verb, "that"], scope: .sentence, needsBoundaryBefore: true))
        }
        // Longest first, so "delete that last sentence" wins over "delete that".
        return result.sorted { $0.words.count > $1.words.count }
    }()

    /// Words that often open a spoken command: "Actually, scratch that."
    /// They go along with the command.
    private static let leadIns: Set<String> = [
        "actually", "no", "oh", "oops", "sorry", "wait", "okay", "ok", "so",
    ]

    /// The first command at or after `from`, applied: the edited tokens and
    /// the range of the original tokens it removed. Lead-ins are never taken
    /// from before `from`.
    private static func applyFirstCommand(_ tokens: [Token], from: Int)
        -> (tokens: [Token], removed: Range<Int>)?
    {
        for index in tokens.indices where index >= from {
            guard case .word = tokens[index] else { continue }
            for command in commands {
                guard let end = matchWords(command.words, in: tokens, at: index) else { continue }
                if let edit = applyCommand(
                    command, in: tokens, start: index, end: end, earliestStart: from)
                {
                    return edit
                }
            }
        }
        return nil
    }

    /// `start..<end` is the command's own word span.
    private static func applyCommand(
        _ command: Command, in tokens: [Token], start: Int, end: Int, earliestStart: Int
    ) -> (tokens: [Token], removed: Range<Int>)? {
        // It must stand on its own: punctuation or the end must follow.
        let next = skipWhitespace(tokens, from: end)
        let followedByEnd = next == tokens.count
        if !followedByEnd {
            guard case .punctuation = tokens[next] else { return nil }
        }

        // Absorb lead-ins ("Actually, ", "No, ") in front of the command, but
        // only a run that itself opens a clause: in "I said no, scratch
        // that" the "no" is part of what is being scratched.
        var commandStart = start
        while let previous = previousWord(tokens, before: commandStart, allowComma: true),
            previous >= earliestStart,
            leadIns.contains(tokens[previous].text.lowercased())
        {
            commandStart = previous
        }
        // "Wait, scratch that" is often heard as "We'd scratch that"; only
        // at the start of a sentence, where "we'd" cannot be prose.
        if let previous = previousWord(tokens, before: commandStart, allowComma: false),
            previous >= earliestStart,
            tokens[previous].text.lowercased() == "we'd",
            previousNonWhitespace(tokens, before: previous).map({ isSentenceEnd(tokens[$0]) })
                ?? true
        {
            commandStart = previous
        }
        if let previous = previousNonWhitespace(tokens, before: commandStart),
            !isClauseBoundary(tokens[previous])
        {
            commandStart = start
        }

        // Corrections never reach into an earlier dictation: a command with
        // nothing before it in this recording is just words.
        guard let before = previousNonWhitespace(tokens, before: commandStart),
            previousWordIndex(tokens, before: commandStart) != nil
        else { return nil }
        if command.needsBoundaryBefore {
            guard isClauseBoundary(tokens[before]) else { return nil }
        }

        // What follows the command: its own punctuation and spacing go with
        // it, except a sentence end that closes the whole text.
        var removalEnd = end
        if !followedByEnd {
            let afterPunctuation = next + 1
            let rest = skipWhitespace(tokens, from: afterPunctuation)
            if rest == tokens.count, case .words = command.scope,
                isSentenceEnd(tokens[next])
            {
                removalEnd = next  // keep the final "."
            } else {
                removalEnd = rest
            }
        }

        let removalStart: Int
        switch command.scope {
        case .sentence:
            removalStart = sentenceStart(tokens, containing: before)
        case .words(let count):
            var cursor = commandStart
            var found = 0
            while found < count, let word = previousWordIndex(tokens, before: cursor) {
                cursor = word
                found += 1
            }
            removalStart = cursor
        }

        var result = tokens
        result.removeSubrange(removalStart..<removalEnd)
        return (result, removalStart..<removalEnd)
    }

    /// Index where the sentence containing `index` begins: after the last
    /// sentence end strictly before it and the one space that follows it.
    private static func sentenceStart(_ tokens: [Token], containing index: Int) -> Int {
        var cursor = index - 1
        while cursor >= 0 {
            if isSentenceEnd(tokens[cursor]) {
                let start = cursor + 1
                if case .punctuation = tokens[cursor], start < tokens.count,
                    case .whitespace = tokens[start]
                {
                    return start + 1
                }
                return start
            }
            cursor -= 1
        }
        return 0
    }

    // MARK: - Inline replacements

    /// Cues that introduce a replacement. Only honored right after a comma.
    private static let replacementCues: [[String]] = [
        ["no", "wait"], ["wait", "no"], ["no", "sorry"], ["i", "mean"], ["or", "rather"],
        ["sorry"], ["actually"], ["no"], ["wait"],
    ]

    private static func applyFirstReplacement(_ tokens: [Token]) -> [Token]? {
        for index in tokens.indices {
            guard case .word = tokens[index] else { continue }
            for cue in replacementCues {
                guard let cueEnd = matchWords(cue, in: tokens, at: index),
                    let edited = applyReplacement(in: tokens, cueStart: index, cueEnd: cueEnd)
                else { continue }
                return edited
            }
        }
        return nil
    }

    private static func applyReplacement(in tokens: [Token], cueStart: Int, cueEnd: Int) -> [Token]? {
        // "<before>, <cue>[,] <after>". The speech model often hears the
        // pause before a two-word cue as a sentence end ("Thursday. No wait,
        // Friday"), so those also count after a period; a one-word cue after
        // a period is too often an ordinary sentence ("No, Tuesday we rest").
        guard let comma = previousNonWhitespace(tokens, before: cueStart) else { return nil }
        let afterSentenceEnd = tokens[comma] == .punctuation(".")
        guard tokens[comma] == .punctuation(",") || (afterSentenceEnd && cueEnd - cueStart > 1)
        else { return nil }

        var afterStart = skipWhitespace(tokens, from: cueEnd)
        if afterStart < tokens.count, tokens[afterStart] == .punctuation(",") {
            afterStart = skipWhitespace(tokens, from: afterStart + 1)
        }

        let before = plainWordsBackward(tokens, endingBefore: comma)
        let after = plainWordsForward(tokens, from: afterStart)

        for length in 1...3 where length <= before.count && length <= after.count {
            let replaced = Array(before.suffix(length))
            let replacement = Array(after.prefix(length))
            if isLikeForLike(
                replaced.map { tokens[$0].text }, replacement.map { tokens[$0].text })
            {
                var result = tokens
                if afterSentenceEnd, let first = replacement.first, case .word(let word) = tokens[first],
                    let kind = valueKind(word.lowercased()), kind != .weekday, kind != .month
                {
                    // It no longer starts a sentence: "Tomorrow" -> "tomorrow".
                    result[first] = .word(word.lowercased())
                }
                result.removeSubrange(replaced[0]..<replacement[0])
                return result
            }
        }
        return nil
    }

    /// Same length, every position either the same word or two different
    /// values of one kind, and at least one such value swap.
    private static func isLikeForLike(_ old: [String], _ new: [String]) -> Bool {
        guard old.count == new.count else { return false }
        var swapped = false
        for (oldWord, newWord) in zip(old, new) {
            let a = oldWord.lowercased()
            let b = newWord.lowercased()
            if a == b { continue }
            guard let kind = valueKind(a), kind == valueKind(b) else { return false }
            swapped = true
        }
        return swapped
    }

    private enum ValueKind { case number, ordinal, weekday, month, relativeDay }

    private static let numberWords: Set<String> = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
        "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen",
        "eighteen", "nineteen", "twenty", "thirty", "forty", "fifty", "sixty", "seventy",
        "eighty", "ninety", "hundred", "thousand", "million", "billion",
    ]
    private static let ordinalWords: Set<String> = [
        "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth",
        "tenth", "eleventh", "twelfth",
    ]
    private static let weekdays: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
    ]
    /// "May" and "March" are left out: as verbs they are far more common.
    private static let months: Set<String> = [
        "january", "february", "april", "june", "july", "august", "september", "october",
        "november", "december",
    ]
    private static let relativeDays: Set<String> = ["today", "tonight", "tomorrow", "yesterday"]

    private static func valueKind(_ word: String) -> ValueKind? {
        if !word.isEmpty, word.allSatisfy(\.isNumber) { return .number }
        if numberWords.contains(word) { return .number }
        if ordinalWords.contains(word) { return .ordinal }
        if weekdays.contains(word) { return .weekday }
        if months.contains(word) { return .month }
        if relativeDays.contains(word) { return .relativeDay }
        // "3rd", "21st"
        if word.count > 2, word.first?.isNumber == true,
            ["st", "nd", "rd", "th"].contains(String(word.suffix(2)))
        {
            return .ordinal
        }
        return nil
    }

    // MARK: - Cue spans (for checking a model's corrections)

    /// Cues that can start a self-correction anywhere in a sentence.
    private static let spanCues: [[String]] = [
        ["no", "wait"], ["wait", "no"], ["no", "sorry"], ["i", "mean"], ["or", "rather"],
        ["scratch", "that"], ["delete", "that"], ["scratch", "the", "last"],
        ["delete", "the", "last"], ["delete", "last"],
    ]
    /// Words that can follow "delete" / "scratch" to say what goes.
    private static let commandObjectWords: Set<String> = [
        "last", "previous", "two", "three", "sentence", "sentences", "word", "words",
        "part", "bit", "line",
    ]

    /// The index of the next word token at or after `start`, skipping only
    /// whitespace, or nil.
    private static func nextWord(_ tokens: [Token], from start: Int) -> Int? {
        var index = start
        while index < tokens.count {
            switch tokens[index] {
            case .word: return index
            case .whitespace: index += 1
            default: return nil
            }
        }
        return nil
    }

    /// Everyday words that only signal a correction right after a comma.
    private static let commaSpanCues: [[String]] = [["sorry"], ["actually"], ["no"], ["wait"]]

    /// For each correction cue in `text`, the lowercased words a faithful
    /// self-correction may remove: the cue (with lead-ins like "actually")
    /// and what precedes it back to the start of its sentence, or the whole
    /// previous sentence when the cue opens a sentence. A cue only counts
    /// right after a clause boundary, and with something before it to take
    /// back. Empty when the text contains no cue. Words after a cue are
    /// never included.
    static func correctableSpans(in text: String) -> [[String]] {
        let tokens = Tokenizer.tokenize(text)
        var spans: [[String]] = []
        for index in tokens.indices {
            guard case .word = tokens[index] else { continue }
            var cueEnd: Int?
            for cue in spanCues {
                if let end = matchWords(cue, in: tokens, at: index) {
                    cueEnd = end
                    break
                }
            }
            if cueEnd == nil, let previous = previousNonWhitespace(tokens, before: index),
                tokens[previous] == .punctuation(",")
            {
                for cue in commaSpanCues {
                    if let end = matchWords(cue, in: tokens, at: index) {
                        cueEnd = end
                        break
                    }
                }
            }
            guard var cueEnd else { continue }

            // "Delete that last sentence", "scratch the last two words": the
            // words naming what goes are part of the command.
            if ["delete", "scratch"].contains(tokens[index].text.lowercased()) {
                var extended = 0
                while extended < 3, let next = nextWord(tokens, from: cueEnd),
                    commandObjectWords.contains(tokens[next].text.lowercased())
                {
                    cueEnd = next + 1
                    extended += 1
                }
            }

            // Like the rules: a cue opens a clause ("five, no wait, six"),
            // so "there was no wait" or "can you delete that file" is prose.
            var cueStart = index
            while let previous = previousWord(tokens, before: cueStart, allowComma: true),
                leadIns.contains(tokens[previous].text.lowercased())
            {
                cueStart = previous
            }
            if let previous = previousNonWhitespace(tokens, before: cueStart),
                !isClauseBoundary(tokens[previous])
            {
                cueStart = index
            }
            guard let before = previousNonWhitespace(tokens, before: cueStart),
                isClauseBoundary(tokens[before])
            else { continue }
            let spanStart = sentenceStart(tokens, containing: before)
            spans.append(
                tokens[spanStart..<cueEnd].compactMap { token in
                    if case .word(let word) = token { return word.lowercased() }
                    return nil
                })
        }
        return spans
    }

    // MARK: - Token helpers

    /// Matches lowercase `words` separated by plain spaces starting at
    /// `index`; returns the index just past the last matched word.
    private static func matchWords(_ words: [String], in tokens: [Token], at index: Int) -> Int? {
        var cursor = index
        for (position, expected) in words.enumerated() {
            if position > 0 {
                guard cursor < tokens.count, case .whitespace(let space) = tokens[cursor],
                    !space.contains(where: \.isNewline)
                else { return nil }
                cursor += 1
            }
            guard cursor < tokens.count, case .word(let word) = tokens[cursor],
                word.lowercased() == expected
            else { return nil }
            cursor += 1
        }
        return cursor
    }

    private static func skipWhitespace(_ tokens: [Token], from index: Int) -> Int {
        var cursor = index
        while cursor < tokens.count, case .whitespace = tokens[cursor] { cursor += 1 }
        return cursor
    }

    private static func previousNonWhitespace(_ tokens: [Token], before index: Int) -> Int? {
        var cursor = index - 1
        while cursor >= 0 {
            if case .whitespace = tokens[cursor] {
                cursor -= 1
                continue
            }
            return cursor
        }
        return nil
    }

    /// The word right before `index`, skipping whitespace and (optionally)
    /// one comma, as in "Actually, scratch that".
    private static func previousWord(_ tokens: [Token], before index: Int, allowComma: Bool) -> Int? {
        guard var cursor = previousNonWhitespace(tokens, before: index) else { return nil }
        if allowComma, tokens[cursor] == .punctuation(",") {
            guard let beforeComma = previousNonWhitespace(tokens, before: cursor) else { return nil }
            cursor = beforeComma
        }
        if case .word = tokens[cursor] { return cursor }
        return nil
    }

    /// The nearest word token before `index`, skipping anything in between.
    private static func previousWordIndex(_ tokens: [Token], before index: Int) -> Int? {
        var cursor = index - 1
        while cursor >= 0 {
            if case .word = tokens[cursor] { return cursor }
            cursor -= 1
        }
        return nil
    }

    /// Indices of the run of words separated by plain spaces that ends right
    /// before `index` (at most 3), in text order.
    private static func plainWordsBackward(_ tokens: [Token], endingBefore index: Int) -> [Int] {
        var result: [Int] = []
        var cursor = index - 1
        while cursor >= 0, result.count < 3 {
            guard case .word = tokens[cursor] else { break }
            result.insert(cursor, at: 0)
            guard cursor > 0, case .whitespace(let space) = tokens[cursor - 1],
                !space.contains(where: \.isNewline)
            else { break }
            cursor -= 2
        }
        return result
    }

    /// Indices of the run of words separated by plain spaces starting at
    /// `index` (at most 3).
    private static func plainWordsForward(_ tokens: [Token], from index: Int) -> [Int] {
        var result: [Int] = []
        var cursor = index
        while cursor < tokens.count, result.count < 3 {
            guard case .word = tokens[cursor] else { break }
            result.append(cursor)
            guard cursor + 1 < tokens.count, case .whitespace(let space) = tokens[cursor + 1],
                !space.contains(where: \.isNewline)
            else { break }
            cursor += 2
        }
        return result
    }

    private static func isSentenceEnd(_ token: Token) -> Bool {
        switch token {
        case .punctuation(let text): return text.contains { ".!?".contains($0) }
        case .whitespace(let text): return text.contains(where: \.isNewline)
        case .word: return false
        }
    }

    private static func isClauseBoundary(_ token: Token) -> Bool {
        if isSentenceEnd(token) { return true }
        if case .punctuation(let text) = token { return text.contains { ",;:".contains($0) } }
        return false
    }
}
