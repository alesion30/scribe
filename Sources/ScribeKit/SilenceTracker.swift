import Foundation

/// Which capture a chunk of audio came from.
package enum CaptureSource: Sendable, Equatable {
    case mic
    case system
}

/// Whether one converted chunk of a source carried sound, judged on the same threshold the mix uses.
package struct AudioActivity: Sendable, Equatable {
    package let source: CaptureSource
    package let isSound: Bool

    package init(source: CaptureSource, isSound: Bool) {
        self.source = source
        self.isSound = isSound
    }
}

/// How long a recording has gone without sound from any of its sources.
///
/// Counted from the last sound, since system audio sends nothing at all while nothing plays.
package struct SilenceTracker: Sendable {
    private var lastSoundAt: Date

    /// A recording that never hears anything has been silent since it started.
    package init(startedAt: Date) {
        lastSoundAt = startedAt
    }

    /// Activity can arrive late or out of order from two queues, so only a later sound moves the mark.
    package mutating func record(_ activity: AudioActivity, at time: Date) {
        guard activity.isSound else { return }
        lastSoundAt = max(lastSoundAt, time)
    }

    package func silence(asOf now: Date) -> TimeInterval {
        max(0, now.timeIntervalSince(lastSoundAt))
    }
}
