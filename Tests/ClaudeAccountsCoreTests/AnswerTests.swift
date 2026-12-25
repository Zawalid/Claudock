import Foundation
import Testing
@testable import ClaudeAccountsCore

/// A made-up question card: what it shows changes the way the real one does.
private final class FakeCard: @unchecked Sendable {
    var screen = AnswerScreen(shows: true, cards: 1, choices: ["Red The warm one", "Green", "Blue The cold one"])
    var readable = true
    var opened: AnswerScreen?
    var stops: [AnswerRefusal?] = []
    /// What pressing does: the card goes and the file has the answer, unless one of these says otherwise.
    var takes = true
    var marksOnly = false
    var records = true
    private(set) var presses: [Int] = []
    private(set) var opens = 0
    private var has = false

    var door: AnswerDoor {
        AnswerDoor(
            look: { self.readable ? self.screen : nil },
            open: {
                self.opens += 1
                if let next = self.opened { self.screen = next }
            },
            press: { index in
                self.presses.append(index)
                guard self.takes else { return }
                if self.marksOnly {
                    self.screen.chosen = [index]
                    return
                }
                self.screen = AnswerScreen(shows: true, cards: 0)
                self.has = self.records
            },
            check: { self.stops.isEmpty ? nil : self.stops.removeFirst() },
            answered: { self.has },
            pause: { _ in await Task.yield() }
        )
    }
}

private let labels = ["Red", "Green", "Blue"]

@Suite struct AnswerTests {
    @Test func pressesTheChoiceAskedForOnce() async {
        let card = FakeCard()
        #expect(await deliverAnswer(2, of: labels, through: card.door) == .answered)
        #expect(card.presses == [2])
        #expect(card.opens == 0)
    }

    @Test func opensTheSessionWhenAnotherIsShown() async {
        let card = FakeCard()
        let question = card.screen
        card.screen = AnswerScreen(shows: false)
        card.opened = question
        #expect(await deliverAnswer(0, of: labels, through: card.door) == .answered)
        #expect(card.opens == 1)
    }

    @Test func nothingIsPressedWhenItMightNotBeThatQuestion() async {
        let cases: [(AnswerRefusal, (FakeCard) -> Void)] = [
            (.changed, { $0.stops = [.changed] }),
            (.gone, { $0.stops = [.gone] }),
            (.unreadable, { $0.readable = false }),
            (.notShown, { $0.screen = AnswerScreen(shows: false) }),
            (.noCard, { $0.screen = AnswerScreen(shows: true, cards: 0) }),
            (.sideBySide, { $0.screen.cards = 2 }),
            (.different, { $0.screen.choices = ["Red", "Blue", "Green"] }),
            (.different, { $0.screen.choices.removeLast() }),
            (.begun, { $0.screen.chosen = [1] }),
            (.begun, { $0.screen.typed = "none of these" }),
            // It changes between the look at the window and the press.
            (.changed, { $0.stops = [nil, .changed] }),
        ]
        for (refusal, arrange) in cases {
            let card = FakeCard()
            arrange(card)
            #expect(await deliverAnswer(0, of: labels, through: card.door) == .refused(refusal), "\(refusal)")
            #expect(card.presses.isEmpty, "\(refusal)")
        }
        let card = FakeCard()
        #expect(await deliverAnswer(3, of: labels, through: card.door) == .refused(.different))
        #expect(card.presses.isEmpty)
    }

    @Test func aPressThatDoesNotAnswerSaysWhatIsLeft() async {
        let marked = FakeCard()
        marked.marksOnly = true
        #expect(await deliverAnswer(1, of: labels, through: marked.door) == .refused(.chosenNotSent))
        #expect(marked.presses == [1])

        let ignored = FakeCard()
        ignored.takes = false
        #expect(await deliverAnswer(1, of: labels, through: ignored.door) == .refused(.notSent))
        #expect(ignored.presses == [1])

        let silent = FakeCard()
        silent.records = false
        #expect(await deliverAnswer(1, of: labels, through: silent.door) == .unconfirmed)
        #expect(silent.presses == [1])
    }

    @Test func aChoiceIsNamedByItsLabelThenWhatItSaysAboutItself() {
        #expect(choicesMatch(["Red The warm one", "Green"], ["Red", "Green"]))
        #expect(choicesMatch(["Yes,  always\nfrom now on", "Yes"], ["Yes, always", "Yes"]))
        #expect(!choicesMatch(["Redder", "Green"], ["Red", "Green"]))
        #expect(!choicesMatch(["Green", "Red"], ["Red", "Green"]))
        #expect(!choicesMatch(["Red"], ["Red", "Green"]))
        #expect(!choicesMatch(["", "Green"], ["", "Green"]))
        #expect(!choicesMatch([], []))
    }
}
