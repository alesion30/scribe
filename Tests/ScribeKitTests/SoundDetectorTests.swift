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

    @Test("閾値を超える部屋の雑音が続いても音とみなさない")
    func steadyRoomToneIsNotSound() {
        var detector = SoundDetector()
        // About -51 dBFS with +6 dB swings: each window clears the mix's 0.003 threshold half the time.
        let room = (0..<600).map { $0.isMultiple(of: 2) ? Float(0.0025) : Float(0.005) }

        #expect(!Self.verdicts(room, into: &detector).contains(true))
    }

    @Test("部屋の雑音より十分に大きい小声の話し声は音とみなす")
    func quietSpeechOverRoomToneIsSound() {
        var detector = SoundDetector()
        _ = Self.verdicts([Float](repeating: 0.0025, count: 20), into: &detector)

        #expect(detector.add(Self.window(rms: 0.01)) == true)
    }

    @Test("大きな音が何分も続けば、ずっと音とみなす")
    func steadyLoudAudioStaysSound() {
        var detector = SoundDetector()
        let loud = (0..<480).map { $0.isMultiple(of: 2) ? Float(0.03) : Float(0.05) }

        #expect(Self.verdicts(loud, into: &detector).dropFirst().allSatisfy { $0 == true })
    }

    @Test("何も鳴っていないシステム音声に音が流れれば音とみなす")
    func playbackAfterDigitalSilenceIsSound() {
        var detector = SoundDetector()
        _ = Self.verdicts([0, 0, 0], into: &detector)

        #expect(detector.add(Self.window(rms: 0.01)) == true)
    }

    @Test("基準の雑音が 0 でも閾値に届かない音は音とみなさない")
    func faintSoundBelowThresholdIsNotSound() {
        var detector = SoundDetector()
        _ = Self.verdicts([0, 0, 0], into: &detector)

        #expect(detector.add(Self.window(rms: 0.002)) == false)
    }

    @Test("半秒に満たないあいだは判定せず、複数の窓をまたぐ入力はまとめて判定する")
    func verdictsFollowWindowBoundaries() {
        var detector = SoundDetector()
        let half = SoundDetector.windowSamples / 2

        #expect(detector.add([Float](repeating: 0, count: half)) == nil)
        #expect(detector.add([Float](repeating: 0, count: half)) == false)

        let quietThenLoud = [Float](repeating: 0, count: SoundDetector.windowSamples) + Self.window(rms: 0.01)
        #expect(detector.add(quietThenLoud) == true)
    }

    @Test("1 分より前の静けさは雑音の基準に使わない")
    func floorForgetsAfterAMinute() {
        var detector = SoundDetector()
        _ = Self.verdicts([0], into: &detector)
        // A minute of steady louder noise: once the silent window leaves the history, the noise is the floor.
        let noise = Self.verdicts([Float](repeating: 0.005, count: SoundDetector.floorWindows), into: &detector)

        #expect(noise.first == true)
        #expect(noise.last == false)
    }
}
