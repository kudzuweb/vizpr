import SwiftUI

/// Draws the transcript's runs with the arrival effect for the current time.
/// It never changes layout: every effect is a transform, opacity or filter on a
/// copy of the graphics context, so the pane measures exactly like plain text.
/// It cannot recolor a run (the run's foreground style is fixed by the `Text`),
/// so the settle cross-fade is an opacity ramp on the settled-color run.
struct TextAnimationRenderer: TextRenderer {
    var animation: TextAnimation
    /// Seconds on the same clock as `WordAttribute.arrivedAt`.
    var now: TimeInterval
    /// Opacity of mutable text relative to settled text: where a settle fade starts.
    var mutableOpacity = VizprSettings.mutableOpacityRatio

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        for line in layout {
            for run in line {
                guard let word = run[WordAttribute.self] else {
                    ctx.draw(run)
                    continue
                }
                let settle = settleOpacity(word)
                if animation.kind == .typewriter {
                    drawTypewriter(run, word: word, settle: settle, in: &ctx)
                } else {
                    var copy = ctx
                    copy.opacity = settle
                    apply(word, bounds: run.typographicBounds.rect, to: &copy) { $0.draw(run) }
                }
            }
        }
    }

    // MARK: - Timing

    private func progress(of word: WordAttribute) -> Double {
        guard word.arrivedAt.isFinite else { return 0 }
        return min(max((now - word.arrivedAt) / animation.duration, 0), 1)
    }

    /// 1 for mutable runs and for settled runs with no fade in progress; the
    /// ramp from `mutableOpacity` to 1 over `settleFadeDuration` otherwise.
    private func settleOpacity(_ word: WordAttribute) -> Double {
        guard animation.settleFade, word.isSettledPart,
              let settledAt = word.settledAt, settledAt > word.arrivedAt else { return 1 }
        let t = min(max((now - settledAt) / TextAnimation.settleFadeDuration, 0), 1)
        return mutableOpacity + (1 - mutableOpacity) * t
    }

    // MARK: - Effects

    private func drawTypewriter(
        _ run: Text.Layout.Run,
        word: WordAttribute,
        settle: Double,
        in ctx: inout GraphicsContext
    ) {
        let progress = progress(of: word)
        // Character k starts at k/n of the way through, then fades in over `window` of the word's time.
        let window = 0.2
        for slice in run.indices.map({ run[$0] }) {
            let position = Double(word.charOffset + slice.startIndex) / Double(max(word.charCount, 1))
            var copy = ctx
            copy.opacity = settle * min(max((progress - position * (1 - window)) / window, 0), 1)
            copy.draw(slice)
        }
    }

    private func apply(
        _ word: WordAttribute,
        bounds: CGRect,
        to ctx: inout GraphicsContext,
        draw: (inout GraphicsContext) -> Void
    ) {
        let progress = progress(of: word)
        let intensity = animation.intensity
        let settle = ctx.opacity
        switch animation.kind {
        case .instant, .typewriter:
            break
        case .fade:
            ctx.opacity = settle * Self.easeOut(progress)
        case .blurIn:
            ctx.opacity = settle * Self.easeOut(progress)
            ctx.addFilter(.blur(radius: intensity * 8 * (1 - Self.easeOut(progress))))
        case .slideUp:
            ctx.opacity = settle * Self.easeOut(progress)
            ctx.translateBy(x: 0, y: intensity * 10 * (1 - Self.easeOut(progress)))
        case .pop:
            let start = 1 - intensity * 0.4
            let scale = start + (1 - start) * Self.easeOutBack(progress)
            ctx.opacity = settle * min(progress * 3, 1)
            ctx.translateBy(x: bounds.midX, y: bounds.midY)
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -bounds.midX, y: -bounds.midY)
        case .glowIn:
            // A blurred copy of the run is the halo, so it takes the text's own color.
            var halo = ctx
            halo.opacity = settle * min(progress * 4, 1) * (1 - Self.easeOut(progress)) * (0.4 + intensity * 0.6)
            halo.addFilter(.blur(radius: max(intensity * 10 * (1 - progress), 0.01)))
            draw(&halo)
            ctx.opacity = settle * min(progress * 4, 1)
        case .wave:
            // The phase follows word index, so a burst of words ripples.
            let bob = Self.waveHeight(intensity) * sin(progress * 2 * .pi + Double(word.index) * 0.9) * (1 - progress)
            ctx.opacity = settle * Self.easeOut(progress)
            ctx.translateBy(x: 0, y: bob)
        }
        draw(&ctx)
    }

    // MARK: - Curves

    static func waveHeight(_ intensity: Double) -> Double { 3 + intensity * 5 }

    static func easeOut(_ t: Double) -> Double { 1 - pow(1 - t, 3) }

    /// Ease-out with a slight overshoot past 1.
    static func easeOutBack(_ t: Double) -> Double {
        let overshoot = 1.4
        return 1 + (overshoot + 1) * pow(t - 1, 3) + overshoot * pow(t - 1, 2)
    }
}
