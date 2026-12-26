import Foundation

/// #1065: the rules of a dub play (PlayNativePayload.dub), apart from the player so that they are checked alone. The page
/// offers another source when such a play ends with `errorCode`, and its address has a token no log may hold.
struct DubPlayback {
    static let errorCode = "DUB_FAILED"
    /// Seconds without a moving picture, the start too. Long enough for both of KSPlayer's engines to try.
    static let stallLimit = 60
    /// A stream that ends this many seconds before its length has died.
    static let earlyEnd = 30.0

    private var position = -1.0
    private var still = 0

    /// Once a second; true when the play has stood still for too long. A pause does not count.
    mutating func isStuck(at position: Double, paused: Bool) -> Bool {
        if position != self.position { still = 0 } else if !paused { still += 1 }
        self.position = position
        return still >= Self.stallLimit
    }

    /// How a play ended. `next`: the viewer or the countdown left at the credits, which is no early end.
    static func failed(error: Bool, next: Bool, position: Double, duration: Double) -> Bool {
        error || (!next && duration.isFinite && position.isFinite && duration - position > earlyEnd)
    }

    /// A player's log line with what may be part of an address left out: whole addresses, names in a playlist, and errors
    /// that carry either. Every such text has one of these signs.
    static func safeLog(_ line: String) -> String {
        line.contains { "/?%".contains($0) } ? "(a line that can hold the stream's address)" : line
    }
}
