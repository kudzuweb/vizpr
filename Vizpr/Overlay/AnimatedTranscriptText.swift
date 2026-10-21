import SwiftUI

/// The transcript text with arrival animation. Lays out exactly like the plain
/// `Text(settled) + Text(mutable)` it replaces, and renders exactly
/// `snapshot.displayed`: the characters come from the snapshot on every body
/// evaluation, and the tracker only supplies timing.
struct AnimatedTranscriptText: View {
    let snapshot: DisplaySnapshot
    let settledStyle: AnyShapeStyle
    let mutableStyle: AnyShapeStyle
    let font: Font
    let animation: TextAnimation
    /// False under Reduce Motion: the text is treated as instant.
    let animated: Bool

    @State private var tracker = WordArrivalTracker()
    @State private var arrivals: [WordArrivalTracker.Arrival] = []
    /// When the last animation in flight ends, on the `arrivedAt` clock.
    @State private var animatingUntil: TimeInterval = 0
    @State private var isAnimating = false
    @State private var hasSeeded = false

    private var effective: TextAnimation { animation.clamped() }
    private var rendersAnimation: Bool { animated && effective.animatesAnything }

    var body: some View {
        Group {
            if rendersAnimation {
                if isAnimating {
                    TimelineView(.animation) { context in
                        transcript(now: context.date.timeIntervalSinceReferenceDate)
                    }
                } else {
                    transcript(now: .infinity)
                }
            } else {
                (Text(snapshot.settled).foregroundStyle(settledStyle)
                    + Text(snapshot.mutableSuffix).foregroundStyle(mutableStyle))
                    .font(font)
            }
        }
        .onChange(of: snapshot, initial: true) { record() }
        .task(id: animatingUntil) { await endAnimation(at: animatingUntil) }
    }

    private func transcript(now: TimeInterval) -> some View {
        AnimatedTranscriptContent(
            snapshot: snapshot,
            arrivals: arrivals,
            settledStyle: settledStyle,
            mutableStyle: mutableStyle,
            font: font,
            animation: effective,
            now: now
        )
    }

    private func record() {
        tracker.stagger = effective.stagger
        let now = Date.timeIntervalSinceReferenceDate
        // Text already on screen when the view appears (a remount, a look change) is not new.
        let recordedAt = hasSeeded ? now : now - Self.alreadyArrivedAge
        hasSeeded = true
        arrivals = tracker.update(
            displayed: snapshot.displayed,
            settledCount: snapshot.settled.count,
            now: recordedAt
        )
        let end = arrivals.reduce(0) { latest, arrival in
            max(
                latest,
                arrival.arrivedAt + effective.duration,
                (arrival.settledAt ?? 0) + TextAnimation.settleFadeDuration
            )
        }
        animatingUntil = end
        isAnimating = end > now
    }

    private func endAnimation(at end: TimeInterval) async {
        let remaining = end - Date.timeIntervalSinceReferenceDate
        guard remaining > 0 else { return }
        try? await Task.sleep(for: .seconds(remaining))
        if !Task.isCancelled { isAnimating = false }
    }

    private static let alreadyArrivedAge: TimeInterval = 3600
}

/// One frame of the animated transcript at a given time: a pure function of its
/// inputs, so tests and renders can pin the clock.
struct AnimatedTranscriptContent: View {
    let snapshot: DisplaySnapshot
    let arrivals: [WordArrivalTracker.Arrival]
    let settledStyle: AnyShapeStyle
    let mutableStyle: AnyShapeStyle
    let font: Font
    let animation: TextAnimation
    let now: TimeInterval

    var body: some View {
        let runs = TranscriptRuns.make(
            displayed: snapshot.displayed,
            settledCount: snapshot.settled.count,
            arrivals: arrivals
        )
        TranscriptRuns.text(from: runs, settledStyle: settledStyle, mutableStyle: mutableStyle)
            .font(font)
            .textRenderer(TextAnimationRenderer(animation: animation, now: now))
    }
}
