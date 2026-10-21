import Foundation

/// Remembers when each word of the displayed transcript first appeared, so the
/// pane animates a word once and never re-animates a revision of it.
///
/// The draft track rewrites the still-changing tail about every 600 ms. Tokens
/// at positions below the previous token count keep their arrival time even if
/// their text changed: a revision swaps in place without animating, so the pane
/// does not strobe. Only tokens at new positions get a new arrival time.
struct WordArrivalTracker: Sendable {
    struct Arrival: Equatable, Sendable {
        /// The word plus its trailing whitespace (leading whitespace rides on the first token).
        let token: String
        /// Time the word starts arriving; later than `now` for staggered words.
        let arrivedAt: TimeInterval
        /// Time the token's first character became part of the settled prefix, if it has.
        /// Equal to `arrivedAt` for a token that arrived already settled.
        let settledAt: TimeInterval?
        let index: Int
        /// Character offset of the token's start within the displayed string.
        let startOffset: Int
    }

    /// Seconds between tokens that arrive in the same update.
    var stagger: TimeInterval

    private(set) var arrivals: [Arrival] = []

    init(stagger: TimeInterval = TextAnimation().stagger) {
        self.stagger = stagger
    }

    /// Records `displayed` at time `now` and returns the arrival of every token.
    /// `settledCount` is the character count of the settled prefix.
    @discardableResult
    mutating func update(displayed: String, settledCount: Int, now: TimeInterval) -> [Arrival] {
        let tokens = Self.tokenize(displayed)
        if tokens.isEmpty || startsNewSession(tokens) {
            arrivals = []
        }

        var result: [Arrival] = []
        result.reserveCapacity(tokens.count)
        var offset = 0
        var newTokenCount = 0
        for (index, token) in tokens.enumerated() {
            let isSettled = offset < settledCount
            if index < arrivals.count {
                let previous = arrivals[index]
                result.append(Arrival(
                    token: token,
                    arrivedAt: previous.arrivedAt,
                    settledAt: previous.settledAt ?? (isSettled ? now : nil),
                    index: index,
                    startOffset: offset
                ))
            } else {
                let arrivedAt = now + Double(newTokenCount) * stagger
                newTokenCount += 1
                result.append(Arrival(
                    token: token,
                    arrivedAt: arrivedAt,
                    settledAt: isSettled ? arrivedAt : nil,
                    index: index,
                    startOffset: offset
                ))
            }
            offset += token.count
        }
        arrivals = result
        return result
    }

    /// A new session begins with text unrelated to the previous first word. The
    /// comparison trims spacing and accepts either word as a prefix of the other,
    /// so a revision of the first word ("Hello" to "Hello,") does not reset.
    private func startsNewSession(_ tokens: [String]) -> Bool {
        guard let previousFirst = arrivals.first?.token, let first = tokens.first else { return false }
        let previousWord = previousFirst.trimmingCharacters(in: .whitespacesAndNewlines)
        let word = first.trimmingCharacters(in: .whitespacesAndNewlines)
        return !word.hasPrefix(previousWord) && !previousWord.hasPrefix(word)
    }

    /// Splits text into tokens: a word plus its trailing whitespace. Leading
    /// whitespace attaches to the first token, and whitespace-only text is one
    /// token. The tokens concatenate to exactly the input.
    static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var currentHasWord = false
        for character in text {
            if character.isWhitespace {
                current.append(character)
            } else {
                // A word character after trailing whitespace starts the next token.
                if currentHasWord, current.last?.isWhitespace == true {
                    tokens.append(current)
                    current = ""
                }
                current.append(character)
                currentHasWord = true
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }
}
