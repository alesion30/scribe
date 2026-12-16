import Foundation
import Testing
@testable import ScribeKit

@Suite("Sound Detector")
struct SoundDetectorTests {
    /// Half a second at the given RMS, as a whole number of sine cycles so the RMS is exact.
    static func window(rms: Float) -> [Float] {
        let amplitude = rms * Float(2).squareRoot()
        return (0..<SoundDetector.windowSamples).map { amplitude * Float(sin(2 * Double.pi * Double($0) / 80)) }
    }

    /// Feeds windows one at a time and returns the verdict on each.
    static func verdicts(_ levels: [Float], into detector: inout SoundDetector) -> [Bool?] {
        levels.map { detector.add(window(rms: $0)) }
    }

    // MARK: - Microphone

    @Test("閾値を超える部屋の雑音が続いても音とみなさない")
    func steadyRoomToneIsNotSound() {
        var mic = SoundDetector(tracksNoiseFloor: true)
        // About -51 dBFS with +6 dB swings: each window clears the mix's 0.003 threshold half the time.
        let room = (0..<600).map { $0.isMultiple(of: 2) ? Float(0.0025) : Float(0.005) }

        #expect(!Self.verdicts(room, into: &mic).contains(true))
    }

    @Test("部屋の雑音より 10 dB 大きい小声の話し声は音とみなす")
    func quietSpeechOverRoomToneIsSound() {
        var mic = SoundDetector(tracksNoiseFloor: true)
        _ = Self.verdicts([Float](repeating: 0.0025, count: 20), into: &mic)

        #expect(mic.add(Self.window(rms: 0.008)) == true)
    }

    @Test("大きな音が何分も続けば、ずっと音とみなす")
    func steadyLoudAudioStaysSound() {
        var mic = SoundDetector(tracksNoiseFloor: true)
        let loud = (0..<600).map { $0.isMultiple(of: 2) ? Float(0.03) : Float(0.05) }

        #expect(Self.verdicts(loud, into: &mic).allSatisfy { $0 == true })
    }

    @Test("2 分より前の静けさは雑音の基準に使わない")
    func floorForgetsAfterTwoMinutes() {
        var mic = SoundDetector(tracksNoiseFloor: true)
        _ = Self.verdicts([0], into: &mic)
        // Steady louder noise: once the silent window leaves the history, the noise is the floor.
        let noise = Self.verdicts([Float](repeating: 0.005, count: SoundDetector.floorWindows), into: &mic)

        #expect(noise.first == true)
        #expect(noise.last == false)
    }

    // MARK: - System audio

    @Test("システム音声は小さめの音が鳴り続けても音とみなす")
    func steadyPlaybackStaysSound() {
        var system = SoundDetector(tracksNoiseFloor: false)
        // Nothing arrives while nothing plays, so playback is the first audio the detector sees.
        let playback = [Float](repeating: 0.01, count: 600)

        #expect(Self.verdicts(playback, into: &system).allSatisfy { $0 == true })
    }

    @Test("システム音声でも閾値に届かない音は音とみなさない")
    func faintPlaybackIsNotSound() {
        var system = SoundDetector(tracksNoiseFloor: false)

        #expect(system.add(Self.window(rms: 0.002)) == false)
    }

    // MARK: - Windows

    @Test("半秒に満たないあいだは判定せず、複数の窓をまたぐ入力はどれかに音があれば音とみなす")
    func verdictsFollowWindowBoundaries() {
        var system = SoundDetector(tracksNoiseFloor: false)
        let half = SoundDetector.windowSamples / 2

        #expect(system.add([Float](repeating: 0, count: half)) == nil)
        #expect(system.add([Float](repeating: 0, count: half)) == false)

        let loudThenQuiet = Self.window(rms: 0.01) + [Float](repeating: 0, count: SoundDetector.windowSamples)
        #expect(system.add(loudThenQuiet) == true)
    }
}
