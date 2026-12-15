import Foundation
import Testing
@testable import ScribeKit

/// Boundaries are written out from the spec (3 minutes, 10 minutes, 4 hours), not read from the constants under test.
@Suite("Meeting Coordinator")
struct MeetingCoordinatorTests {
    static let origin = Date(timeIntervalSince1970: 1_700_000_000)

    static func at(minutes: Double, seconds: Double = 0) -> Date {
        origin.addingTimeInterval(minutes * 60 + seconds)
    }

    /// 10:00-10:30 in test time, with the origin as 10:00.
    static let standup = CalendarEvent(
        id: "standup",
        title: "定例",
        start: at(minutes: 0),
        end: at(minutes: 30),
        attendees: ["a@example.com", "b@example.com"]
    )

    static let standupInfo = MeetingInfo(event: standup)

    /// Recording linked to the standup, started from its prompt at 10:00.
    static func recordingStandup() -> MeetingCoordinator {
        var coordinator = MeetingCoordinator()
        _ = coordinator.tick(now: at(minutes: 0), events: [standup], silence: 0)
        _ = coordinator.startFromPrompt(standup.occurrence, now: at(minutes: 0))
        return coordinator
    }

    static func isIdle(_ coordinator: MeetingCoordinator) -> Bool {
        if case .idle = coordinator.state { true } else { false }
    }

    // MARK: - Start prompt

    @Test("予定の開始時に一度だけ録音を確認する")
    func startPromptOncePerOccurrence() {
        var coordinator = MeetingCoordinator()

        #expect(coordinator.tick(now: Self.at(minutes: -1), events: [Self.standup], silence: 0) == [])
        #expect(coordinator.tick(now: Self.at(minutes: 0), events: [Self.standup], silence: 0) == [.promptStart(Self.standup)])
        #expect(coordinator.tick(now: Self.at(minutes: 5), events: [Self.standup], silence: 0) == [])
    }

    @Test("繰り返す予定は回ごとに確認する")
    func recurringOccurrencesPromptSeparately() {
        var coordinator = MeetingCoordinator()
        let nextWeek = CalendarEvent(
            id: Self.standup.id,
            title: Self.standup.title,
            start: Self.at(minutes: 7 * 24 * 60),
            end: Self.at(minutes: 7 * 24 * 60 + 30),
            attendees: []
        )

        _ = coordinator.tick(now: Self.at(minutes: 0), events: [Self.standup, nextWeek], silence: 0)
        let effects = coordinator.tick(now: Self.at(minutes: 7 * 24 * 60), events: [Self.standup, nextWeek], silence: 0)

        #expect(effects.contains(.promptStart(nextWeek)))
    }

    @Test("終わった予定は確認しない")
    func endedEventNotPrompted() {
        var coordinator = MeetingCoordinator()

        #expect(coordinator.tick(now: Self.at(minutes: 30), events: [Self.standup], silence: 0) == [])
    }

    @Test("答えなければ録音しないまま、終了時に確認を取り下げる")
    func unansweredStartPromptRecordsNothing() {
        var coordinator = MeetingCoordinator()
        _ = coordinator.tick(now: Self.at(minutes: 0), events: [Self.standup], silence: 0)

        #expect(coordinator.tick(now: Self.at(minutes: 15), events: [Self.standup], silence: 0) == [])
        #expect(coordinator.tick(now: Self.at(minutes: 30), events: [Self.standup], silence: 0) == [.withdrawStartPrompt(Self.standup.occurrence)])
        #expect(Self.isIdle(coordinator))
    }

    @Test("確認から開始すると予定の情報で録音する")
    func startFromPromptRecordsEvent() {
        var coordinator = MeetingCoordinator()
        _ = coordinator.tick(now: Self.at(minutes: 0), events: [Self.standup], silence: 0)

        let effects = coordinator.startFromPrompt(Self.standup.occurrence, now: Self.at(minutes: 1))

        #expect(effects.last == .startRecording(Self.standupInfo))
        #expect(Self.standupInfo.title == "定例")
        #expect(Self.standupInfo.attendees == ["a@example.com", "b@example.com"])
    }

    @Test("予定の終了後、取り下げる前に届いた答えでも録音しない")
    func lateAnswerBeforeWithdrawalIgnored() {
        var coordinator = MeetingCoordinator()
        _ = coordinator.tick(now: Self.at(minutes: 0), events: [Self.standup], silence: 0)

        #expect(coordinator.startFromPrompt(Self.standup.occurrence, now: Self.at(minutes: 45)) == [])
        #expect(Self.isIdle(coordinator))
    }

    @Test("終わった予定の確認に遅れて答えても録音しない")
    func lateAnswerAfterEventEndIgnored() {
        var coordinator = MeetingCoordinator()
        _ = coordinator.tick(now: Self.at(minutes: 0), events: [Self.standup], silence: 0)
        _ = coordinator.tick(now: Self.at(minutes: 30), events: [Self.standup], silence: 0)

        #expect(coordinator.startFromPrompt(Self.standup.occurrence, now: Self.at(minutes: 31)) == [])
        #expect(Self.isIdle(coordinator))
    }

    @Test("録音中に始まった予定は確認しない")
    func noStartPromptWhileRecording() {
        var coordinator = MeetingCoordinator()
        _ = coordinator.startManually(event: nil, now: Self.at(minutes: -10))

        #expect(coordinator.tick(now: Self.at(minutes: 0), events: [Self.standup], silence: 0) == [])
    }

    @Test("録音中に始まった予定は、停止したあとまだ続いていれば確認する")
    func eventStartedDuringRecordingPromptedAfterStop() {
        var coordinator = MeetingCoordinator()
        _ = coordinator.startManually(event: nil, now: Self.at(minutes: -10))
        _ = coordinator.tick(now: Self.at(minutes: 0), events: [Self.standup], silence: 0)
        _ = coordinator.stopAndSave()

        #expect(coordinator.tick(now: Self.at(minutes: 2), events: [Self.standup], silence: 0) == [.promptStart(Self.standup)])
    }

    @Test("予定の途中で停止しても、同じ回をもう一度確認しない")
    func stoppedMidEventNotPromptedAgain() {
        var coordinator = Self.recordingStandup()
        _ = coordinator.stopAndSave()

        #expect(coordinator.tick(now: Self.at(minutes: 10), events: [Self.standup], silence: 0) == [])
    }

    @Test("録音を始められなかったら待機に戻り、同じ回をもう一度確認しない")
    func startFailureReturnsToIdle() {
        var coordinator = Self.recordingStandup()

        #expect(coordinator.recordingStartFailed() == [])
        #expect(Self.isIdle(coordinator))
        #expect(coordinator.tick(now: Self.at(minutes: 1), events: [Self.standup], silence: 0) == [])
    }

    // MARK: - Manual start

    @Test("予定なしで手動で開始するとタイトルなしで録音する")
    func manualStartWithoutEvent() {
        var coordinator = MeetingCoordinator()

        let effects = coordinator.startManually(event: nil, now: Self.at(minutes: 0))

        #expect(effects == [.startRecording(MeetingInfo(event: nil))])
        #expect(MeetingInfo(event: nil).title == nil)
        #expect(MeetingInfo(event: nil).attendees.isEmpty)
        // No event means no end time to prompt on; only silence or the cap can.
        #expect(coordinator.tick(now: Self.at(minutes: 120), events: [], silence: 0) == [])
    }

    @Test("進行中の予定で手動で開始すると、予定の確認を取り下げて予定の終了で確認する")
    func manualStartWithOngoingEvent() {
        var coordinator = MeetingCoordinator()
        _ = coordinator.tick(now: Self.at(minutes: 0), events: [Self.standup], silence: 0)

        let effects = coordinator.startManually(event: Self.standup, now: Self.at(minutes: 5))

        #expect(effects == [.withdrawStartPrompt(Self.standup.occurrence), .startRecording(Self.standupInfo)])
        #expect(coordinator.tick(now: Self.at(minutes: 30), events: [Self.standup], silence: 0) == [.promptEnd])
    }

    @Test("録音中の手動開始は何もしない")
    func manualStartWhileRecordingIgnored() {
        var coordinator = Self.recordingStandup()

        #expect(coordinator.startManually(event: nil, now: Self.at(minutes: 1)) == [])
    }

    // MARK: - End prompt

    @Test("予定の終了時刻で終了を確認し、自分では止めない")
    func endPromptAtEventEnd() {
        var coordinator = Self.recordingStandup()

        #expect(coordinator.tick(now: Self.at(minutes: 29, seconds: 59), events: [Self.standup], silence: 0) == [])
        #expect(coordinator.tick(now: Self.at(minutes: 30), events: [Self.standup], silence: 0) == [.promptEnd])
        #expect(coordinator.tick(now: Self.at(minutes: 35), events: [Self.standup], silence: 0) == [])
    }

    @Test("3 分の無音で終了を確認し、2 分 59 秒では確認しない")
    func endPromptAfterThreeMinutesOfSilence() {
        var coordinator = MeetingCoordinator()
        _ = coordinator.startManually(event: nil, now: Self.at(minutes: 0))

        #expect(coordinator.tick(now: Self.at(minutes: 10), events: [], silence: 2 * 60 + 59) == [])
        #expect(coordinator.tick(now: Self.at(minutes: 10, seconds: 1), events: [], silence: 3 * 60) == [.promptEnd])
    }

    @Test("答えなければ 10 分後にもう一度確認する")
    func unansweredEndPromptRepeatsAfterTenMinutes() {
        var coordinator = Self.recordingStandup()
        _ = coordinator.tick(now: Self.at(minutes: 30), events: [Self.standup], silence: 0)

        #expect(coordinator.tick(now: Self.at(minutes: 39, seconds: 59), events: [Self.standup], silence: 0) == [])
        #expect(coordinator.tick(now: Self.at(minutes: 40), events: [Self.standup], silence: 0) == [.promptEnd])
    }

    @Test("続けるなら、その 10 分後にもう一度確認する")
    func continueRepeatsTenMinutesLater() {
        var coordinator = Self.recordingStandup()
        _ = coordinator.tick(now: Self.at(minutes: 30), events: [Self.standup], silence: 0)

        #expect(coordinator.continueRecording(now: Self.at(minutes: 32)) == [])
        #expect(coordinator.tick(now: Self.at(minutes: 40), events: [Self.standup], silence: 0) == [])
        #expect(coordinator.tick(now: Self.at(minutes: 41, seconds: 59), events: [Self.standup], silence: 0) == [])
        #expect(coordinator.tick(now: Self.at(minutes: 42), events: [Self.standup], silence: 0) == [.promptEnd])
    }

    @Test("無音で確認して答えがなければ、話が再開していても 10 分後にもう一度確認する")
    func unansweredSilencePromptRepeats() {
        var coordinator = MeetingCoordinator()
        _ = coordinator.startManually(event: nil, now: Self.at(minutes: 0))
        _ = coordinator.tick(now: Self.at(minutes: 3), events: [], silence: 3 * 60)

        #expect(coordinator.tick(now: Self.at(minutes: 12, seconds: 59), events: [], silence: 30) == [])
        #expect(coordinator.tick(now: Self.at(minutes: 13), events: [], silence: 30) == [.promptEnd])
    }

    @Test("無音で確認して続けるなら、話が再開していても 10 分後にもう一度確認する")
    func continuedSilencePromptRepeats() {
        var coordinator = MeetingCoordinator()
        _ = coordinator.startManually(event: nil, now: Self.at(minutes: 0))
        _ = coordinator.tick(now: Self.at(minutes: 3), events: [], silence: 3 * 60)
        _ = coordinator.continueRecording(now: Self.at(minutes: 4))

        #expect(coordinator.tick(now: Self.at(minutes: 13, seconds: 59), events: [], silence: 30) == [])
        #expect(coordinator.tick(now: Self.at(minutes: 14), events: [], silence: 30) == [.promptEnd])
    }

    @Test("停止して保存すると確認を取り下げて録音を止める")
    func stopAndSaveFromEndPrompt() {
        var coordinator = Self.recordingStandup()
        _ = coordinator.tick(now: Self.at(minutes: 30), events: [Self.standup], silence: 0)

        #expect(coordinator.stopAndSave() == [.withdrawEndPrompt, .stopRecording(.user)])
        #expect(Self.isIdle(coordinator))
    }

    @Test("録音中に取り込みが止まったら、確認を取り下げて録音を止め、保存に回す")
    func captureStoppedStopsRecording() {
        var coordinator = Self.recordingStandup()
        _ = coordinator.tick(now: Self.at(minutes: 30), events: [Self.standup], silence: 0)

        #expect(coordinator.captureStopped() == [.withdrawEndPrompt, .stopRecording(.captureStopped)])
        #expect(Self.isIdle(coordinator))
    }

    @Test("録音していないときの停止と続けるは何もしない")
    func answersWhileIdleIgnored() {
        var coordinator = MeetingCoordinator()

        #expect(coordinator.stopAndSave() == [])
        #expect(coordinator.continueRecording(now: Self.at(minutes: 0)) == [])
        #expect(coordinator.recordingStartFailed() == [])
        #expect(coordinator.captureStopped() == [])
    }

    // MARK: - Duration cap

    @Test("録音が 4 時間に達したら自動で止める")
    func stopsAtFourHours() {
        var coordinator = MeetingCoordinator()
        _ = coordinator.startManually(event: nil, now: Self.at(minutes: 0))

        #expect(coordinator.tick(now: Self.at(minutes: 239, seconds: 59), events: [], silence: 0) == [])
        #expect(coordinator.tick(now: Self.at(minutes: 240), events: [], silence: 0) == [.stopRecording(.maxDuration)])
        #expect(Self.isIdle(coordinator))
    }

    @Test("4 時間の上限では、出ている終了の確認より停止を優先して取り下げる")
    func capWithdrawsPendingEndPrompt() {
        var coordinator = MeetingCoordinator()
        _ = coordinator.startManually(event: nil, now: Self.at(minutes: 0))
        _ = coordinator.tick(now: Self.at(minutes: 235), events: [], silence: 3 * 60)

        let effects = coordinator.tick(now: Self.at(minutes: 245), events: [], silence: 13 * 60)

        #expect(effects == [.withdrawEndPrompt, .stopRecording(.maxDuration)])
    }
}
