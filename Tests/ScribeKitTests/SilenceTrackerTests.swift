import Foundation
import Synchronization
import Testing
@testable import ScribeKit

@Suite("Silence Tracker")
struct SilenceTrackerTests {
    static let start = Date(timeIntervalSince1970: 1_000_000)

    static func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    @Test("何も届かなければ録音開始から無音が続いている")
    func silentSinceStartWithoutReports() {
        let tracker = SilenceTracker(startedAt: Self.start)

        #expect(tracker.silence(asOf: Self.at(180)) == 180)
    }

    @Test("音があると無音はそこから数え直す")
    func soundResetsSilence() {
        var tracker = SilenceTracker(startedAt: Self.start)

        tracker.record(AudioActivity(source: .mic, isSound: true), at: Self.at(60))
        tracker.record(AudioActivity(source: .mic, isSound: false), at: Self.at(90))

        #expect(tracker.silence(asOf: Self.at(100)) == 40)
    }

    @Test("マイクが無音でもシステム音声に音があれば無音ではない")
    func anySourceWithSoundCounts() {
        var tracker = SilenceTracker(startedAt: Self.start)

        for second in stride(from: 0.0, through: 300, by: 10) {
            tracker.record(AudioActivity(source: .mic, isSound: false), at: Self.at(second))
            tracker.record(AudioActivity(source: .system, isSound: true), at: Self.at(second))
        }

        #expect(tracker.silence(asOf: Self.at(300)) == 0)
    }

    @Test("届かなくなったソースは無音の検出を妨げない")
    func stalledSourceDoesNotBlock() {
        var tracker = SilenceTracker(startedAt: Self.start)

        // System audio plays, then sends nothing at all, while the mic keeps reporting quiet.
        tracker.record(AudioActivity(source: .system, isSound: true), at: Self.at(30))
        for second in stride(from: 40.0, through: 300, by: 10) {
            tracker.record(AudioActivity(source: .mic, isSound: false), at: Self.at(second))
        }

        #expect(tracker.silence(asOf: Self.at(300)) == 270)
    }

    @Test("遅れて届いた古い音で無音の起点は戻らない")
    func lateSoundDoesNotRewind() {
        var tracker = SilenceTracker(startedAt: Self.start)

        tracker.record(AudioActivity(source: .mic, isSound: true), at: Self.at(100))
        tracker.record(AudioActivity(source: .system, isSound: true), at: Self.at(50))

        #expect(tracker.silence(asOf: Self.at(120)) == 20)
    }

    // MARK: - Source recorder

    @Test("録音中のチャンクごとに音の有無を通知する")
    func recorderReportsSoundAndQuiet() throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("scribe-tests-\(UUID().uuidString).mic.wav").path
        defer { try? FileManager.default.removeItem(atPath: path) }

        let reports = Mutex<[Bool]>([])
        let recorder = try SourceRecorder(label: "Mic", path: path, sampleRate: 16000, channels: 1) { isSound in
            reports.withLock { $0.append(isSound) }
        }

        // Speech-level audio, then room tone at about -57 dBFS, which must count as quiet.
        for _ in 0..<5 {
            recorder.append(Self.tone(amplitude: 0.1, count: 1600))
        }
        for _ in 0..<5 {
            recorder.append(Self.tone(amplitude: 0.002, count: 1600))
        }
        _ = recorder.finish()

        let reported = reports.withLock { $0 }
        #expect(reported.first == true)
        #expect(reported.last == false)
    }

    static func tone(amplitude: Float, count: Int) -> [Float] {
        (0..<count).map { i in amplitude * sinf(2.0 * .pi * 440 * Float(i) / 16000) }
    }
}
