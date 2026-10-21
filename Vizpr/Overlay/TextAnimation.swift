import Foundation

/// How newly arrived words appear in the transcript pane. Animation changes how
/// glyphs are drawn, never which characters exist: the rendered text is always
/// exactly `DisplaySnapshot.displayed` (the string commit injects).
struct TextAnimation: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        case instant, fade, blurIn, slideUp, pop, typewriter, glowIn, wave
    }

    var kind = Kind.instant
    /// Seconds one word takes to arrive.
    var duration = 0.25
    /// Seconds between words that arrive in the same update.
    var stagger = 0.04
    /// 0...1: blur radius, slide distance, pop scale, glow strength, wave height.
    var intensity = 0.5
    /// Cross-fade a word from the mutable to the settled color when it settles.
    var settleFade = false

    /// Today's behavior: the transcript swaps whole, nothing animates.
    static let neutral = TextAnimation()

    static let durationRange = 0.05...1.5
    static let staggerRange = 0.0...0.2
    static let intensityRange = 0.0...1.0
    /// How long a word takes to fade from the mutable to the settled color.
    static let settleFadeDuration = 0.3

    func clamped() -> TextAnimation {
        var result = self
        result.duration = duration.clamped(to: Self.durationRange)
        result.stagger = stagger.clamped(to: Self.staggerRange)
        result.intensity = intensity.clamped(to: Self.intensityRange)
        return result
    }

    /// True when the renderer has anything to draw beyond plain text.
    var animatesAnything: Bool { kind != .instant || settleFade }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double {
        // NaN (a corrupt settings file) falls to the lower bound.
        isNaN ? range.lowerBound : Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
