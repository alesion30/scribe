import Accelerate

/// Decides, half a second at a time, whether one capture source carries sound.
///
/// Judged against the source's own noise floor: a built-in mic set low meters room tone near -51 dBFS and quiet speech only near -42 dBFS.
package struct SoundDetector: Sendable {
    /// Short enough to catch a few words, long enough to average out clicks in room tone.
    static let windowSamples = Int(AudioWriter.sampleRate / 2)

    /// One minute, so even a busy meeting leaves a pause in it to measure the floor from.
    static let floorWindows = 120

    /// About +9.5 dB: room tone strays up to +7 dB over its quietest window, quiet speech reaches +10 dB.
    static let marginOverFloor: Float = 3

    /// About -34 dBFS, well above room tone, so audio that stays loud for minutes is never taken for silence.
    static let alwaysSoundLevel: Float = 0.02

    private var sumSquares: Float = 0
    private var filled = 0
    private var recentLevels: [Float] = []

    package init() {}

    /// Feed converted 16 kHz samples.
    ///
    /// Returns whether any window that closed in them carried sound, or nil when none closed.
    package mutating func add(_ samples: [Float]) -> Bool? {
        var heard: Bool?
        var start = 0
        while start < samples.count {
            let count = min(Self.windowSamples - filled, samples.count - start)
            var segmentSquares: Float = 0
            samples.withUnsafeBufferPointer { buffer in
                vDSP_svesq(buffer.baseAddress! + start, 1, &segmentSquares, vDSP_Length(count))
            }
            sumSquares += segmentSquares
            filled += count
            start += count

            if filled == Self.windowSamples {
                let isSound = closeWindow()
                heard = (heard ?? false) || isSound
            }
        }
        return heard
    }

    private mutating func closeWindow() -> Bool {
        let level = (sumSquares / Float(filled)).squareRoot()
        sumSquares = 0
        filled = 0

        recentLevels.append(level)
        if recentLevels.count > Self.floorWindows {
            recentLevels.removeFirst()
        }
        // Includes this window, so a window quieter than every recent one never counts as sound.
        let floor = recentLevels.min() ?? level
        let overFloor = max(RecordingFinalizer.silenceLevelThreshold, floor * Self.marginOverFloor)
        return level >= min(Self.alwaysSoundLevel, overFloor)
    }
}
