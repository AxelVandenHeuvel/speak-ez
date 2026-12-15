import Testing
@testable import SpeakEzKit

@Suite struct LiveTypingTests {
    @Test func appendingTypesOnlyTheNewEnding() {
        #expect(LiveTyping.edit(from: "So I think", to: "So I think we should")
            == LiveTyping.Edit(deleteCount: 0, insert: " we should"))
    }

    @Test func revisionsDeleteBackToWhereTheTextsDiffer() {
        #expect(LiveTyping.edit(from: "deploy the new b.", to: "deploy the new build to")
            == LiveTyping.Edit(deleteCount: 1, insert: "uild to"))
        #expect(LiveTyping.edit(from: "Yeah.", to: "So I think")
            == LiveTyping.Edit(deleteCount: 5, insert: "So I think"))
    }

    @Test func shorterTextOnlyDeletes() {
        #expect(LiveTyping.edit(from: "Hello there. Delete that", to: "Hello there.")
            == LiveTyping.Edit(deleteCount: 12, insert: ""))
        #expect(LiveTyping.edit(from: "Hello", to: "") == LiveTyping.Edit(deleteCount: 5, insert: ""))
    }

    @Test func sameTextIsNoEdit() {
        #expect(LiveTyping.edit(from: "Same", to: "Same").isEmpty)
        #expect(LiveTyping.edit(from: "", to: "").isEmpty)
    }

    @Test func countsCharactersNotCodeUnits() {
        // One backspace removes one visible character, emoji included.
        #expect(LiveTyping.edit(from: "ok 👍🏽", to: "ok")
            == LiveTyping.Edit(deleteCount: 2, insert: ""))
    }

    @Test func lineBreaksAreNeverTyped() {
        #expect(LiveTyping.typeable("Dear Sam,\nThanks") == "Dear Sam, Thanks")
        #expect(LiveTyping.typeable("one\n\ntwo\tthree") == "one two three")
        #expect(LiveTyping.typeable("ends with \n") == "ends with ")
    }

    @Test func fieldCheckToleratesNonBreakingSpaces() {
        #expect(LiveTyping.fieldShowsTyped("so we\u{00A0}", typed: "so we "))
        #expect(LiveTyping.fieldShowsTyped("so we", typed: "so we"))
        #expect(!LiveTyping.fieldShowsTyped("so wee", typed: "so we "))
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
        #expect(placed.keptContext + LiveTyping.joining(placed.dictated, after: placed.keptContext)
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
