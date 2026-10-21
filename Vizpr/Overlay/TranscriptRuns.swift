import SwiftUI

/// Per-token facts the text renderer reads back from a laid-out `Text` run.
struct WordAttribute: TextAttribute {
    /// `.infinity` marks a token the tracker has not recorded yet; it draws hidden.
    var arrivedAt: TimeInterval
    var settledAt: TimeInterval?
    var index: Int
    /// Characters in the whole token, including trailing whitespace.
    var charCount: Int
    /// Characters of the token that precede this run (nonzero for the settled-boundary split's second half).
    var charOffset: Int
    /// True for the part of the token inside the settled prefix.
    var isSettledPart: Bool
}

/// One styled piece of the transcript. The pieces concatenate to exactly the
/// displayed string: that is the WYSIWYG guarantee for the animated pane.
struct TranscriptRun: Equatable {
    var text: String
    var word: WordAttribute
}

enum TranscriptRuns {
    /// Splits `displayed` into per-token runs, cutting a token in two where it
    /// straddles the settled boundary. Arrival times come from `arrivals` by
    /// token position; a position the tracker has not recorded yet is hidden.
    /// Text comes only from `displayed`, never from `arrivals`, so a stale
    /// tracker can change timing but never the characters.
    static func make(
        displayed: String,
        settledCount: Int,
        arrivals: [WordArrivalTracker.Arrival]
    ) -> [TranscriptRun] {
        var runs: [TranscriptRun] = []
        var offset = 0
        for (index, token) in WordArrivalTracker.tokenize(displayed).enumerated() {
            let arrival = index < arrivals.count ? arrivals[index] : nil
            let settledLength = min(max(settledCount - offset, 0), token.count)
            let pieces = [
                (String(token.prefix(settledLength)), 0, true),
                (String(token.dropFirst(settledLength)), settledLength, false)
            ]
            for (text, charOffset, isSettledPart) in pieces where !text.isEmpty {
                runs.append(TranscriptRun(
                    text: text,
                    word: WordAttribute(
                        arrivedAt: arrival?.arrivedAt ?? .infinity,
                        settledAt: arrival?.settledAt,
                        index: index,
                        charCount: token.count,
                        charOffset: charOffset,
                        isSettledPart: isSettledPart
                    )
                ))
            }
            offset += token.count
        }
        return runs
    }

    /// The runs as one concatenated `Text`, each carrying its attribute and the
    /// existing settled or mutable foreground style.
    static func text(
        from runs: [TranscriptRun],
        settledStyle: AnyShapeStyle,
        mutableStyle: AnyShapeStyle
    ) -> Text {
        runs.reduce(Text(verbatim: "")) { text, run in
            text + Text(verbatim: run.text)
                .foregroundStyle(run.word.isSettledPart ? settledStyle : mutableStyle)
                .customAttribute(run.word)
        }
    }
}
