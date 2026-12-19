import Testing

@testable import SpeakEzKit

@Suite struct LiveTypingTests {
    @Test func appendingTypesOnlyTheNewEnding() {
        #expect(
            LiveTyping.edit(from: "So I think", to: "So I think we should")
                == LiveTyping.Edit(deleteCount: 0, insert: " we should"))
    }

    @Test func revisionsDeleteBackToWhereTheTextsDiffer() {
        #expect(
            LiveTyping.edit(from: "deploy the new b.", to: "deploy the new build to")
                == LiveTyping.Edit(deleteCount: 1, insert: "uild to"))
        #expect(
            LiveTyping.edit(from: "Yeah.", to: "So I think")
                == LiveTyping.Edit(deleteCount: 5, insert: "So I think"))
    }

    @Test func shorterTextOnlyDeletes() {
        #expect(
            LiveTyping.edit(from: "Hello there. Delete that", to: "Hello there.")
                == LiveTyping.Edit(deleteCount: 12, insert: ""))
        #expect(LiveTyping.edit(from: "Hello", to: "") == LiveTyping.Edit(deleteCount: 5, insert: ""))
    }

    @Test func sameTextIsNoEdit() {
        #expect(LiveTyping.edit(from: "Same", to: "Same").isEmpty)
        #expect(LiveTyping.edit(from: "", to: "").isEmpty)
    }

    @Test func countsCharactersNotCodeUnits() {
        // One backspace removes one visible character, emoji included.
        #expect(
            LiveTyping.edit(from: "ok 👍🏽", to: "ok")
                == LiveTyping.Edit(deleteCount: 2, insert: ""))
    }

    @Test func lineBreaksAreNeverTyped() {
        #expect(LiveTyping.typeable("Dear Sam,\nThanks") == "Dear Sam, Thanks")
        #expect(LiveTyping.typeable("one\n\ntwo\tthree") == "one two three")
        #expect(LiveTyping.typeable("ends with \n") == "ends with ")
    }

    @Test func controlCharactersCannotSendTerminalShortcuts() {
        #expect(LiveTyping.typeable("Review\u{1B}the\u{7F}tests.\r\nNext.") == "Review the tests. Next.")
        #expect(LiveTyping.typeable("Cafe\u{301} 👨‍💻") == "Cafe\u{301} 👨‍💻")
    }

    @Test func partialAppendsRequireMatchingCaretAndFieldGrowth() {
        func partial(_ added: Int, _ advance: Int) -> String? {
            LiveTyping.partialAppend(
                from: "One", to: "One two three", added: added, caretAdvance: advance)
        }
        #expect(partial(0, 0) == "One")
        #expect(partial(4, 4) == "One two")
        #expect(partial(10, 0) == nil)
        #expect(partial(1, 2) == nil)
        #expect(partial(-1, -1) == nil)
        #expect(partial(11, 11) == nil)
        #expect(
            LiveTyping.partialAppend(
                from: "A", to: "A👍🏽 yes", added: 2, caretAdvance: 2) == nil)
        #expect(
            LiveTyping.partialAppend(
                from: "A", to: "A👍🏽 yes", added: 4, caretAdvance: 4) == "A👍🏽")
    }

    @Test func fieldCheckToleratesNonBreakingSpaces() {
        #expect(LiveTyping.fieldShowsTyped("so we\u{00A0}", typed: "so we "))
        #expect(LiveTyping.fieldShowsTyped("so we", typed: "so we"))
        #expect(!LiveTyping.fieldShowsTyped("so wee", typed: "so we "))
        // Smart quotes: TextEdit and Notes turn typed apostrophes curly.
        #expect(LiveTyping.fieldShowsTyped("And I\u{2019}ll send", typed: "And I'll send"))
        #expect(LiveTyping.fieldShowsTyped("\u{201C}ship it\u{201D}", typed: "\"ship it\""))
        #expect(!LiveTyping.fieldShowsTyped("And I\u{2019}d send", typed: "And I'll send"))
    }
}

@Suite struct DictationPlacementTests {
    private let context =
        "Testing to see if this is working. Yeah, I was thinking about getting back to them later."

    @Test func scratchThatReachesTheLastSentenceOfAnEarlierDictation() {
        let placed = LiveTyping.correctAcross(context: context, dictated: "Wait, scratch that.")
        #expect(placed.keptContext == "Testing to see if this is working. ")
        #expect(placed.dictated == "")
    }

    @Test func misheardWaitStillCounts() {
        let placed = LiveTyping.correctAcross(context: context, dictated: "We'd scratch that.")
        #expect(placed.keptContext == "Testing to see if this is working. ")
        #expect(placed.dictated == "")
    }

    @Test func whatFollowsTheCommandIsKept() {
        let placed = LiveTyping.correctAcross(
            context: context, dictated: "Scratch that. I'll call them tomorrow.")
        #expect(placed.keptContext == "Testing to see if this is working. ")
        #expect(placed.dictated == "I'll call them tomorrow.")
    }

    @Test func lastWordsCanBeDeletedAcrossDictations() {
        let placed = LiveTyping.correctAcross(
            context: "See you on Friday", dictated: "Delete the last word.")
        // The sentence's period stays, attached to the new last word.
        #expect(placed.keptContext == "See you on")
        #expect(placed.dictated == ".")
        #expect(
            placed.keptContext + LiveTyping.joining(placed.dictated, after: placed.keptContext)
                == "See you on.")
    }

    @Test func ordinaryDictationsLeaveTheContextAlone() {
        let placed = LiveTyping.correctAcross(context: context, dictated: "We'd love to come.")
        #expect(placed.keptContext == context)
        #expect(placed.dictated == "We'd love to come.")
        // "we'd" mid-sentence is prose, not a misheard "wait".
        let prose = LiveTyping.correctAcross(
            context: "If it fails,", dictated: "we'd scratch that.")
        #expect(prose.keptContext == "If it fails,")
    }

    @Test func commandsAlreadyInTheFieldAreNeverActedOn() {
        let placed = LiveTyping.correctAcross(
            context: "First. Second, scratch that.", dictated: "Third.")
        #expect(placed.keptContext == "First. Second, scratch that.")
        #expect(placed.dictated == "Third.")
    }

    @Test func emptyContextOrDictationChangesNothing() {
        #expect(LiveTyping.correctAcross(context: "", dictated: "Scratch that.") == ("", "Scratch that."))
        #expect(LiveTyping.correctAcross(context: context, dictated: "") == (context, ""))
    }

    @Test func aNewDictationGetsASpaceAfterTheLastOne() {
        #expect(LiveTyping.joining("We'd go.", after: "later.") == " We'd go.")
        #expect(LiveTyping.joining("Hello", after: "") == "Hello")
        #expect(LiveTyping.joining("Hello", after: "later. ") == "Hello")
        #expect(LiveTyping.joining("Hello", after: "Dear Sam,\n") == "Hello")
    }

    @Test func continuingASentenceDropsTheCapital() {
        #expect(LiveTyping.joining("And then we left.", after: "We ate") == " and then we left.")
        #expect(LiveTyping.joining("Thanks", after: "Hi Sam,") == " thanks")
        #expect(LiveTyping.joining("I agree.", after: "Well") == " I agree.")
        #expect(LiveTyping.joining("Then we left.", after: "We ate.") == " Then we left.")
    }

    @Test func punctuationAttachesWithoutASpace() {
        #expect(LiveTyping.joining(", and then", after: "We ate") == ", and then")
    }

    @Test func rawTextKeepsItsCaseAndSeparatorInPreviewAndFinalInsertion() {
        let raw = "Alice, um, Alice said scratch that."
        for context in ["Call", "Hi,", "Done.", ""] {
            let fallback: LiveTyping.Spacing? = context.isEmpty ? .continuation : nil
            let preview = LiveTyping.joining(
                raw, after: context, fallbackSpacing: fallback, fixCapitalization: false)
            #expect(preview == " " + raw)
            for sentEdit in [false, true] {
                let action = LiveTyping.finalAction(
                    context: context, keptContext: context, final: raw, sentEdit: sentEdit,
                    fieldIntact: true, fallbackSpacing: fallback, fixCapitalization: false)
                #expect(action == (sentEdit ? .revise(context + preview) : .paste(preview)))
            }
        }
        #expect(LiveTyping.joining("Alice", after: "Call ", fixCapitalization: false) == "Alice")
        #expect(LiveTyping.joining(", Alice", after: "Hi", fixCapitalization: false) == ", Alice")
    }
}

@Suite struct LiveTypingHunkTests {
    private func roundTrips(_ old: String, _ new: String) throws -> [LiveTyping.Hunk] {
        let hunks = try #require(LiveTyping.hunks(from: old, to: new))
        #expect(LiveTyping.applying(hunks, to: old) == new)
        return hunks
    }

    @Test func anEarlyFixTouchesOnlyThatWord() throws {
        // The bug: one early difference must not rewrite everything after it.
        let old = "which I we guess this thing is tray mounted. And then I will add foam."
        let new = "which I guess this thing is tray mounted. And then I will add foam."
        let hunks = try roundTrips(old, new)
        #expect(hunks.count == 1)
        #expect(hunks[0].length + hunks[0].replacement.utf16.count <= 4)
    }

    @Test func severalScatteredFixesStaySmall() throws {
        let old = "So um I think. Before. We should uh deploy the the build."
        let new = "So I think before. We should deploy the build."
        let hunks = try roundTrips(old, new)
        #expect(hunks.count >= 3)
        let touched = hunks.reduce(0) { $0 + $1.length + $1.replacement.utf16.count }
        #expect(touched < old.utf16.count / 2)
    }

    @Test func hunksAreInOrderAndDoNotOverlap() throws {
        let hunks = try roundTrips("a b c d e f g", "a x c d y f g z")
        for (first, second) in zip(hunks, hunks.dropFirst()) {
            #expect(first.offset + first.length <= second.offset)
        }
    }

    @Test func edgeCases() throws {
        #expect(try roundTrips("same text", "same text").isEmpty)
        _ = try roundTrips("", "all new")
        _ = try roundTrips("all gone", "")
        _ = try roundTrips("emoji 👍🏽 here", "emoji 🎉 here")
        _ = try roundTrips("line one\nline two", "line one\n\nline two")
    }

    @Test func longDictationsAreCompared() throws {
        let words = (0..<600).map { "word\($0)" }
        let old = words.joined(separator: " ")
        var changed = words
        changed[10] = "changed"
        changed[300] = "middle"
        let hunks = try roundTrips(old, changed.joined(separator: " "))
        #expect(hunks.count == 2)
    }
}

@Suite struct FinalDeliveryTests {
    private let sentence = "It would get the claim wrong."

    @Test func aShorterPreviewNeverTriggersASecondCopy() {
        // The period disappeared while cleanup was running. Pasting the
        // final sentence after the remaining 28 characters doubled it.
        let remaining = String(sentence.dropLast())
        let intact = LiveTyping.fieldShowsTyped(remaining, typed: sentence)
        #expect(!intact)
        #expect(
            LiveTyping.finalAction(
                context: "", keptContext: "", final: sentence, sentEdit: true, fieldIntact: intact)
                == .leaveAlone)
    }

    @Test func aClearedOrDetachedFieldIsLeftAlone() {
        #expect(
            LiveTyping.finalAction(
                context: "Prior text.", keptContext: "Prior text.", final: sentence,
                sentEdit: true, fieldIntact: false) == .leaveAlone)
    }

    @Test func confirmedPreviewOnlyNeedsThePeriod() {
        let final = LiveTyping.finalAction(
            context: "", keptContext: "", final: sentence, sentEdit: true, fieldIntact: true)
        #expect(final == .revise(sentence))
        #expect(
            LiveTyping.edit(from: String(sentence.dropLast()), to: sentence)
                == LiveTyping.Edit(deleteCount: 0, insert: "."))
    }

    @Test func consecutiveDictationsWithAnUnreadableCaret() {
        let sentences = [
            "Okay, testing again.",
            "Testing to see if this is going to work the way I want it.",
            "Testing to see if it's gonna fix the spacing.",
        ]
        var memory = LiveTyping.SpacingMemory<Int>()
        var field = ""
        for sentence in sentences {
            memory.begin(in: 1, context: nil)
            let preview = LiveTyping.typeable(
                LiveTyping.joining(
                    String(sentence.dropLast()), after: "", fallbackSpacing: memory.fallback))
            let completed = preview + "."
            for sentEdit in [false, true] {
                let action = LiveTyping.finalAction(
                    context: "", keptContext: "", final: sentence,
                    sentEdit: sentEdit, fieldIntact: true, fallbackSpacing: memory.fallback)
                #expect(action == (sentEdit ? .revise(completed) : .paste(completed)))
            }
            field += completed
            memory.finish(final: sentence, inserted: true)
        }
        #expect(field == sentences.joined(separator: " "))
    }

    @Test func aNewTargetOrReadableEmptyFieldStartsFresh() {
        var memory = LiveTyping.SpacingMemory<Int>()
        memory.begin(in: 1, context: nil)
        memory.finish(final: "Done.", inserted: true)
        memory.begin(in: 2, context: nil)
        #expect(memory.fallback == nil)
        memory.finish(final: "Again.", inserted: true)
        memory.begin(in: 2, context: "")
        #expect(memory.fallback == nil)
    }

    @Test func manualInputBreaksContinuityEvenDuringFinalization() {
        var memory = LiveTyping.SpacingMemory<Int>()
        memory.begin(in: 1, context: nil)
        memory.finish(final: "Done.", inserted: true)
        memory.invalidate()
        memory.begin(in: 1, context: nil)
        #expect(memory.fallback == nil)
        memory.finish(final: "Again.", inserted: true)
        memory.begin(in: 1, context: nil)
        memory.invalidate(keepingPreview: true)
        #expect(memory.fallback == .newSentence)
        memory.finish(final: "Interrupted.", inserted: true)
        memory.begin(in: 1, context: nil)
        #expect(memory.fallback == nil)
    }

    @Test func aRevertedPreviewPreservesSpacingButAnUnconfirmedEditClearsIt() {
        var memory = LiveTyping.SpacingMemory<Int>()
        memory.begin(in: 1, context: nil)
        memory.finish(final: "Done. ", inserted: true)
        memory.begin(in: 1, context: nil)
        memory.finish(final: "", inserted: true)
        memory.begin(in: 1, context: nil)
        #expect(memory.fallback == .newSentence)
        memory.finish(final: "Unconfirmed.", inserted: false)
        memory.begin(in: 1, context: nil)
        #expect(memory.fallback == nil)
    }

    @Test func inferredSpacingCannotChangeEarlierText() {
        let spacing = LiveTyping.Spacing(after: "One.")
        #expect(
            LiveTyping.finalAction(
                context: "", keptContext: "", final: "", sentEdit: true,
                fieldIntact: true, fallbackSpacing: spacing) == .revise(""))
        #expect(
            LiveTyping.finalAction(
                context: "", keptContext: "", final: "Two.", sentEdit: true,
                fieldIntact: false, fallbackSpacing: spacing) == .leaveAlone)
    }

    @Test func inferredSpacingRespectsPunctuationAndVisibleWhitespace() {
        let spacing = LiveTyping.Spacing(after: "We ate")
        #expect(LiveTyping.joining("And left.", after: "", fallbackSpacing: spacing) == " and left.")
        #expect(LiveTyping.joining(", then", after: "", fallbackSpacing: spacing) == ", then")
        #expect(LiveTyping.joining("Next.", after: "Done. ", fallbackSpacing: spacing) == "Next.")
        #expect(LiveTyping.joining("Next.", after: "Done!", fallbackSpacing: spacing) == " Next.")
        #expect(LiveTyping.joining("  ", after: "", fallbackSpacing: spacing).isEmpty)
    }

    @Test func noPreviewStillPastesExactlyOnce() {
        #expect(
            LiveTyping.finalAction(
                context: "Earlier.", keptContext: "Earlier.", final: sentence,
                sentEdit: false, fieldIntact: true) == .paste(" " + sentence))
    }

    @Test func switchingFieldsDuringCleanupNeverPastesIntoTheNewField() {
        for context in ["", "Earlier."] {
            #expect(
                LiveTyping.finalAction(
                    context: context, keptContext: context, final: sentence,
                    sentEdit: false, fieldIntact: false) == .leaveAlone)
        }
    }

    @Test func aSpokenCorrectionCanReviseContextEvenWithoutAPreview() {
        #expect(
            LiveTyping.finalAction(
                context: "One. Two.", keptContext: "One. ", final: "Three.",
                sentEdit: false, fieldIntact: true) == .revise("One. Three."))
        #expect(
            LiveTyping.finalAction(
                context: "One. Two.", keptContext: "One. ", final: "Three.",
                sentEdit: false, fieldIntact: false) == .leaveAlone)
    }

    @Test func intentionalRepetitionIsPreserved() {
        let repeated = sentence + " " + sentence
        #expect(
            LiveTyping.finalAction(
                context: "", keptContext: "", final: repeated,
                sentEdit: true, fieldIntact: true) == .revise(repeated))
    }
}
