import Foundation

/// Pure helpers for typing the live transcript straight into the focused text
/// field while the user talks (like macOS Dictation), so the field grows and
/// wraps exactly as it will with the final text.
///
/// The text already typed is revised in place: keep the longest common
/// prefix, delete the rest with backspaces, type the new ending.
public enum LiveTyping {
    /// How to turn the text already typed into the desired text.
    public struct Edit: Equatable, Sendable {
        /// Backspaces to press (one per character).
        public var deleteCount: Int
        /// Text to type after deleting.
        public var insert: String

        public init(deleteCount: Int, insert: String) {
            self.deleteCount = deleteCount
            self.insert = insert
        }

        public var isEmpty: Bool { deleteCount == 0 && insert.isEmpty }
    }

    /// One local change: replace `length` UTF-16 units at `offset` (in the
    /// old text) with `replacement`.
    public struct Hunk: Equatable, Sendable {
        public var offset: Int
        public var length: Int
        public var replacement: String

        public init(offset: Int, length: Int, replacement: String) {
            self.offset = offset
            self.length = length
            self.replacement = replacement
        }
    }

    /// The word-level changes that turn `old` into `new`, in order, each as
    /// small as the words allow, so revising a long dictation only touches
    /// what differs instead of everything after the first difference. Offsets
    /// are UTF-16 (what Accessibility ranges count). Nil when the texts are
    /// too long to compare word by word.
    public static func hunks(from old: String, to new: String) -> [Hunk]? {
        let a = Tokenizer.tokenize(old).map(\.text)
        let b = Tokenizer.tokenize(new).map(\.text)
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix,
            a[a.count - 1 - suffix] == b[b.count - 1 - suffix]
        {
            suffix += 1
        }
        let oldMiddle = Array(a[prefix..<(a.count - suffix)])
        let newMiddle = Array(b[prefix..<(b.count - suffix)])
        guard oldMiddle.count * newMiddle.count <= 4_000_000 else { return nil }

        // Longest common subsequence of tokens; what is not in it changed.
        let n = oldMiddle.count
        let m = newMiddle.count
        var table = [[Int32]](repeating: [Int32](repeating: 0, count: m + 1), count: n + 1)
        if n > 0, m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    table[i][j] =
                        oldMiddle[i] == newMiddle[j]
                        ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
                }
            }
        }

        var hunks: [Hunk] = []
        var offset = a[..<prefix].reduce(0) { $0 + $1.utf16.count }
        var pendingStart: Int?
        var pendingLength = 0
        var pendingText = ""
        func flush() {
            if let start = pendingStart {
                hunks.append(Hunk(offset: start, length: pendingLength, replacement: pendingText))
            }
            pendingStart = nil
            pendingLength = 0
            pendingText = ""
        }
        var i = 0
        var j = 0
        while i < n || j < m {
            if i < n, j < m, oldMiddle[i] == newMiddle[j] {
                flush()
                offset += oldMiddle[i].utf16.count
                i += 1
                j += 1
            } else if j < m, i == n || table[i][j + 1] >= table[i + 1][j] {
                if pendingStart == nil { pendingStart = offset }
                pendingText += newMiddle[j]
                j += 1
            } else {
                if pendingStart == nil { pendingStart = offset }
                pendingLength += oldMiddle[i].utf16.count
                offset += oldMiddle[i].utf16.count
                i += 1
            }
        }
        flush()
        return hunks
    }

    /// Applies hunks to a text (for checking them; the field applies them
    /// for real).
    public static func applying(_ hunks: [Hunk], to text: String) -> String {
        var units = Array(text.utf16)
        for hunk in hunks.reversed() {
            units.replaceSubrange(
                hunk.offset..<(hunk.offset + hunk.length), with: Array(hunk.replacement.utf16))
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// The edit that turns `typed` into `desired`, touching as little of the
    /// end of the text as possible.
    public static func edit(from typed: String, to desired: String) -> Edit {
        let common = zip(typed, desired).prefix { $0 == $1 }.count
        return Edit(
            deleteCount: typed.count - common,
            insert: String(desired.dropFirst(common)))
    }

    /// Applies spoken corrections in `dictated` that reach back into
    /// `context`, the text already before the cursor ("Wait, scratch that."
    /// right after an earlier dictation removes that dictation's last
    /// sentence). Returns the part of the context that survives (a prefix of
    /// it) and what is left of the dictation; unchanged when nothing reaches
    /// back.
    public static func correctAcross(context: String, dictated: String)
        -> (keptContext: String, dictated: String)
    {
        SpokenCorrections.applyAcross(context: context, dictated: dictated)
            ?? (context, dictated)
    }

    /// `text` as it should continue `context`: a space when it would
    /// otherwise run into the previous word or sentence ("later.We'd"), and
    /// no sentence-start capital when it continues an unfinished sentence.
    public static func joining(_ text: String, after context: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let last = context.last else { return text }
        guard !last.isWhitespace else { return text }
        let continuesSentence = last.isLetter || last.isNumber || last == "," || last == ";"
        let body = continuesSentence ? LivePreview.lowercasingSentenceStart(text) : text
        let attachesToPrevious = text.first.map { ".,;:!?)]}%".contains($0) } ?? false
        return attachesToPrevious ? body : " " + body
    }

    /// The live transcript as it is safe to type key by key: line breaks
    /// become spaces, because Return sends the message in chat apps. The
    /// final text (pasted, not typed) keeps its line breaks.
    public static func typeable(_ text: String) -> String {
        var result = ""
        for character in text {
            if character.isNewline || character == "\t" {
                if result.last != " " { result.append(" ") }
            } else {
                result.append(character)
            }
        }
        return result
    }

    /// Whether the text before the caret, as the app reports it, is what was
    /// typed there. Editors may swap spaces for non-breaking ones (web rich
    /// text keeps a trailing space visible that way); nothing else counts.
    public static func fieldShowsTyped(_ fieldText: String, typed: String) -> Bool {
        normalized(fieldText) == normalized(typed)
    }

    private static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{00A0}", with: " ")
    }
}
