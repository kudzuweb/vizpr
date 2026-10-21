import AppKit
import SwiftUI
import Testing
@testable import Vizpr

/// The tracker decides which words animate; a mistake here either strobes the
/// pane on every draft revision or skips animations, and neither crashes.
@Suite("Word arrival tracking")
struct WordArrivalTrackerTests {
    private func times(_ arrivals: [WordArrivalTracker.Arrival]) -> [TimeInterval] {
        arrivals.map(\.arrivedAt)
    }

    @Test("Tokens concatenate to the exact input", arguments: [
        "hello world",
        "  leading and  double  spaces ",
        "line one\nline two\n\nline four",
        "Wait, what? Yes -- (really) \"quoted\".",
        "   ",
        "trailing   ",
        "tab\tseparated\u{00A0}words",
        ""
    ])
    func tokensConcatenate(input: String) {
        #expect(WordArrivalTracker.tokenize(input).joined() == input)
    }

    @Test("A token is a word plus trailing whitespace; leading whitespace joins the first token")
    func tokenShape() {
        #expect(WordArrivalTracker.tokenize("  one  two\nthree") == ["  one  ", "two\n", "three"])
        #expect(WordArrivalTracker.tokenize("   ") == ["   "])
    }

    @Test("Appended words get new times, and earlier words keep theirs")
    func appendKeepsOldTimes() {
        var tracker = WordArrivalTracker(stagger: 0.1)
        tracker.update(displayed: "one two ", settledCount: 0, now: 10)
        let after = tracker.update(displayed: "one two three four ", settledCount: 0, now: 20)
        #expect(times(after) == [10, 10.1, 20, 20.1])
    }

    @Test("Revising the tail inside the old count never re-animates")
    func revisionDoesNotRestart() {
        var tracker = WordArrivalTracker(stagger: 0.1)
        tracker.update(displayed: "we went to the stor", settledCount: 0, now: 5)
        let revised = tracker.update(displayed: "we went to the store", settledCount: 0, now: 5.6)
        #expect(revised.last?.token == "store")
        #expect(times(revised) == [5, 5.1, 5.2, 5.3, 5.4])
    }

    @Test("Shrinking then growing animates only the positions that are new again")
    func shrinkThenGrow() {
        var tracker = WordArrivalTracker(stagger: 0)
        tracker.update(displayed: "a b c d ", settledCount: 0, now: 1)
        let shrunk = tracker.update(displayed: "a b ", settledCount: 0, now: 2)
        #expect(times(shrunk) == [1, 1])
        let regrown = tracker.update(displayed: "a b x y z ", settledCount: 0, now: 3)
        #expect(times(regrown) == [1, 1, 3, 3, 3])
    }

    @Test("A new session resets, both after empty text and on unrelated first words")
    func newSessionResets() {
        var tracker = WordArrivalTracker(stagger: 0)
        tracker.update(displayed: "first session text", settledCount: 0, now: 1)
        tracker.update(displayed: "", settledCount: 0, now: 2)
        #expect(times(tracker.update(displayed: "first again", settledCount: 0, now: 3)) == [3, 3])
        #expect(times(tracker.update(displayed: "different start entirely", settledCount: 0, now: 4)) == [4, 4, 4])
    }

    @Test("Revising the first word ('Hello' to 'Hello,') does not reset")
    func firstWordRevisionKeepsState() {
        var tracker = WordArrivalTracker(stagger: 0)
        tracker.update(displayed: "Hello world", settledCount: 0, now: 1)
        #expect(times(tracker.update(displayed: "Hello, world again", settledCount: 0, now: 2)) == [1, 1, 2])
    }

    @Test("Stagger offsets count from zero within each update")
    func staggerOffsets() {
        var tracker = WordArrivalTracker(stagger: 0.05)
        let first = tracker.update(displayed: "a b c ", settledCount: 0, now: 100)
        #expect(zip(times(first), [100, 100.05, 100.1]).allSatisfy { abs($0 - $1) < 1e-9 })
        let second = tracker.update(displayed: "a b c d e ", settledCount: 0, now: 200)
        #expect(zip(times(second), [100, 100.05, 100.1, 200, 200.05]).allSatisfy { abs($0 - $1) < 1e-9 })
    }

    @Test("settledAt is recorded once, when the token's start first falls inside the settled prefix")
    func settledAtRecordedOnce() {
        var tracker = WordArrivalTracker(stagger: 0)
        tracker.update(displayed: "one two three", settledCount: 0, now: 1)
        let settledOne = tracker.update(displayed: "one two three", settledCount: 4, now: 2)
        #expect(settledOne.map(\.settledAt) == [2, nil, nil])
        let settledTwo = tracker.update(displayed: "one two three four", settledCount: 8, now: 3)
        #expect(settledTwo.map(\.settledAt) == [2, 3, nil, nil])
    }

    @Test("A token that arrives already settled records settledAt equal to its arrival")
    func arrivesSettled() {
        var tracker = WordArrivalTracker(stagger: 0.1)
        let arrivals = tracker.update(displayed: "one two ", settledCount: 4, now: 7)
        #expect(arrivals.map(\.settledAt) == [7, nil])
    }
}

@MainActor
@Suite("Animated transcript rendering")
struct AnimatedTranscriptTests {
    private let styles = (settled: AnyShapeStyle(Color.white), mutable: AnyShapeStyle(Color.gray))

    @Test("Runs concatenate to displayed, including when a token straddles the settled boundary")
    func runsAreWYSIWYG() {
        let snapshot = DisplaySnapshot(settled: "Hello, wor", live: "ld and  more", draft: " text.")
        // "wor|ld" straddles the settled boundary; the double space and draft joiner must survive.
        let arrivals = WordArrivalTracker().updated(snapshot, now: 0)
        let runs = TranscriptRuns.make(
            displayed: snapshot.displayed,
            settledCount: snapshot.settled.count,
            arrivals: arrivals
        )
        #expect(runs.map(\.text).joined() == snapshot.displayed)
        let straddle = runs.filter { $0.word.index == 1 }
        #expect(straddle.map(\.text) == ["wor", "ld "])
        #expect(straddle.map(\.word.isSettledPart) == [true, false])
        #expect(Set(straddle.map(\.word.arrivedAt)).count == 1)
    }

    @Test("Stale arrivals change timing but never the characters")
    func staleArrivalsKeepText() {
        let runs = TranscriptRuns.make(displayed: "one two three", settledCount: 0, arrivals: [])
        #expect(runs.map(\.text).joined() == "one two three")
        #expect(runs.allSatisfy { $0.word.arrivedAt == .infinity })
    }

    /// The overlay measures the pane with plain text, so the animated text must wrap identically.
    @Test("Animated text lays out to the same size as plain Text at a wrapping width")
    func layoutMatchesPlainText() {
        let snapshot = DisplaySnapshot(
            settled: "The quick brown fox jumps over the lazy dog. ",
            live: "Pack my box with five dozen liquor jugs, then ",
            draft: "sphinx of black quartz judge my vow, and more words to wrap."
        )
        let font = Font.system(size: 16, weight: .regular, design: .rounded)
        let arrivals = WordArrivalTracker().updated(snapshot, now: 0)
        // Several widths, because a size change shows up as a different wrap at only some of them.
        for width in stride(from: CGFloat(200), through: 330, by: 5) {
            let plain = NSHostingView(rootView: (
                Text(snapshot.settled).foregroundStyle(styles.settled)
                    + Text(snapshot.mutableSuffix).foregroundStyle(styles.mutable)
            ).font(font).frame(width: width, alignment: .leading).fixedSize(horizontal: false, vertical: true))
            for kind in TextAnimation.Kind.allCases {
                let animated = NSHostingView(rootView: AnimatedTranscriptContent(
                    snapshot: snapshot,
                    arrivals: arrivals,
                    settledStyle: styles.settled,
                    mutableStyle: styles.mutable,
                    font: font,
                    animation: TextAnimation(kind: kind, intensity: 1),
                    now: 0.1
                ).frame(width: width, alignment: .leading).fixedSize(horizontal: false, vertical: true))
                #expect(animated.fittingSize == plain.fittingSize, "kind \(kind) at width \(width)")
            }
        }
    }
}

extension WordArrivalTracker {
    /// A tracker's arrivals for a single snapshot, for tests that need timing inputs.
    func updated(_ snapshot: DisplaySnapshot, now: TimeInterval) -> [Arrival] {
        var copy = self
        return copy.update(displayed: snapshot.displayed, settledCount: snapshot.settled.count, now: now)
    }
}

@Suite("Text animation settings")
struct TextAnimationSettingsTests {
    @Test("clamped() pulls every field into its range and survives NaN")
    func clamping() {
        let wild = TextAnimation(kind: .wave, duration: 99, stagger: -1, intensity: .nan, settleFade: true).clamped()
        #expect(wild.duration == 1.5)
        #expect(wild.stagger == 0)
        #expect(wild.intensity == 0)
        #expect(wild.kind == .wave && wild.settleFade)
    }

    @Test("The neutral animation is instant and animates nothing")
    func neutralIsInstant() {
        #expect(TextAnimation.neutral.kind == .instant)
        #expect(!TextAnimation.neutral.animatesAnything)
    }

    @Test("Encoding round-trips")
    func roundTrip() throws {
        let animation = TextAnimation(kind: .glowIn, duration: 0.6, stagger: 0.1, intensity: 0.9, settleFade: true)
        let decoded = try JSONDecoder().decode(TextAnimation.self, from: JSONEncoder().encode(animation))
        #expect(decoded == animation)
    }
}
