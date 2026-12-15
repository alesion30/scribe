import AppKit
import AVFoundation
import ScribeKit
import ScreenCaptureKit

/// A recording between its start and its stop effect.
private struct ActiveRecording {
    let session: RecordingSession
    /// Kept from the start effect, because the stop effect does not carry it.
    let info: MeetingInfo
    let directory: MeetingDirectory
    let hook: String
    var silence: SilenceTracker
}

private enum SaveOutcome: Sendable {
    case saved
    /// Every source was near-silent, so there is no audio.wav to hand on.
    case noAudio
    case failed(String)
}

/// Feeds the calendar, the clock and the user's choices to the coordinator and carries out what it decides.
@MainActor
final class MeetingController {
    private static let tickInterval: TimeInterval = 15
    private static let staleCheckInterval: TimeInterval = 24 * 60 * 60

    /// Called after anything that may have changed `state`.
    var onChange: () -> Void = {}
    var state: MeetingState { coordinator.state }

    private var coordinator = MeetingCoordinator()
    private let calendar = CalendarReader()
    private let notifier = Notifier()
    private var active: ActiveRecording?
    /// Finishes once every recording stopped so far has been saved.
    private var saves: Task<Void, Never>?
    private var lastStaleCheck: Date?

    func start() {
        notifier.onResponse = { [weak self] in self?.handle($0) }
        notifier.register()

        DistributedNotificationCenter.default().addObserver(
            forName: Notice.notificationName,
            object: nil,
            queue: .main
        ) { @Sendable [weak self] notification in
            guard let notice = Notice(userInfo: notification.userInfo) else { return }
            MainActor.assumeIsolated { self?.relay(notice) }
        }

        let timer = Timer(timeInterval: Self.tickInterval, repeats: true) { @Sendable [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // Common modes, so the 4-hour cap and the end prompt still come while the menu is open.
        RunLoop.main.add(timer, forMode: .common)

        Task {
            // In turn, notifications first: on a first launch no event is read before its prompt can show.
            await notifier.requestAuthorization()
            await calendar.requestAccess()
            requestCaptureAccess()
            tick()
        }
    }

    func ongoingEvents() -> [CalendarEvent] {
        calendar.events(at: Date())
    }

    func startRecording(event: CalendarEvent?) {
        let now = Date()
        execute(coordinator.startManually(event: event, now: now), now: now)
    }

    func stopAndSave() {
        execute(coordinator.stopAndSave(), now: Date())
    }

    /// Stops a recording under way, and returns once every recording is saved and handed to its hook.
    func stopAndFinishSaving() async {
        stopAndSave()
        await saves?.value
    }

    // MARK: - Inputs

    private func tick() {
        let now = Date()
        let silence = active?.silence.silence(asOf: now) ?? 0
        execute(coordinator.tick(now: now, events: calendar.events(at: now), silence: silence), now: now)
        checkStale(now: now)
    }

    private func handle(_ response: NotificationResponse) {
        let now = Date()
        switch response {
        case .startRecording(let occurrence):
            execute(coordinator.startFromPrompt(occurrence, now: now), now: now)
        case .stopAndSave(let recording):
            guard recording == active?.directory.id else { return }
            execute(coordinator.stopAndSave(), now: now)
        case .continueRecording(let recording):
            guard recording == active?.directory.id else { return }
            execute(coordinator.continueRecording(now: now), now: now)
        case .open(let url):
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Effects

    /// `now` is the time the input was given, so the recording and the coordinator agree on when it started.
    private func execute(_ effects: [MeetingEffect], now: Date) {
        for effect in effects {
            switch effect {
            case .promptStart(let event):
                notifier.promptStart(event)
            case .withdrawStartPrompt(let occurrence):
                notifier.withdrawStartPrompt(occurrence)
            case .startRecording(let info):
                startRecording(info, at: now)
            case .promptEnd:
                if let active {
                    notifier.promptEnd(meetingTitle: active.info.title, recording: active.directory.id)
                }
            case .withdrawEndPrompt:
                notifier.withdrawEndPrompt()
            case .stopRecording(let reason):
                stopRecording(reason)
            }
        }
        onChange()
    }

    private func startRecording(_ info: MeetingInfo, at now: Date) {
        let config = loadConfig()
        let meetingsDir = URL(fileURLWithPath: config.resolvedMeetingsDir)
        let directory = MeetingDirectory(url: meetingsDir.appendingPathComponent(MeetingDirectory.id(startedAt: now)))

        let session: RecordingSession
        do {
            try FileManager.default.createDirectory(at: meetingsDir, withIntermediateDirectories: true)
            // Fails on an id already taken: a second recording started within the same second would share its files.
            try FileManager.default.createDirectory(at: directory.url, withIntermediateDirectories: false)
            session = try RecordingSession(
                output: directory.file(MeetingDirectory.audioFile).path,
                startedAt: now,
                captureMic: !config.resolvedNoMic,
                captureSystem: !config.resolvedNoSystem,
                onActivity: { [weak self] activity in
                    // Silence moves nothing in the tracker, so only sound is worth a hop to the main actor.
                    guard activity.isSound else { return }
                    let time = Date()
                    Task { @MainActor in self?.heard(activity, at: time, in: directory) }
                }
            )
        } catch {
            reportStartFailure(error)
            return
        }

        active = ActiveRecording(
            session: session,
            info: info,
            directory: directory,
            hook: config.resolvedHook,
            silence: SilenceTracker(startedAt: now)
        )
        session.start(
            onStarted: {},
            onFailure: { [weak self] error in
                Task { @MainActor in self?.captureFailed(error, in: directory) }
            },
            onInterrupted: { [weak self] error in
                Task { @MainActor in self?.captureInterrupted(error, in: directory) }
            }
        )
    }

    /// `directory` identifies the recording, so a late callback from a stopped one cannot touch the next.
    private func heard(_ activity: AudioActivity, at time: Date, in directory: MeetingDirectory) {
        guard active?.directory == directory else { return }
        active?.silence.record(activity, at: time)
    }

    private func captureFailed(_ error: any Error, in directory: MeetingDirectory) {
        guard let recording = active, recording.directory == directory else { return }
        active = nil
        recording.session.abandon()
        // Capture never went live, so what is left is no meeting; kept, it would be reported as one left behind.
        try? FileManager.default.removeItem(at: directory.url)
        reportStartFailure(error)
    }

    /// Capture was live, so the audio up to here is a meeting worth saving, not a failed start to throw away.
    private func captureInterrupted(_ error: any Error, in directory: MeetingDirectory) {
        guard active?.directory == directory else { return }
        Log.error("Recording stopped partway: \(error.localizedDescription)")
        notifier.show(title: "録音が途中で止まりました", body: "\(Self.captureFailureMessage(error))\nここまでの録音を保存します。")
        execute(coordinator.captureStopped(), now: Date())
    }

    private func reportStartFailure(_ error: any Error) {
        Log.error("Recording could not start: \(error.localizedDescription)")
        execute(coordinator.recordingStartFailed(), now: Date())
        notifier.show(title: "録音を開始できませんでした", body: Self.captureFailureMessage(error))
    }

    /// ScribeKit's messages tell a terminal user what to do; the fix for the app is different.
    private static func captureFailureMessage(_ error: any Error) -> String {
        // Some macOS versions apply a new screen recording grant only to a process started after it.
        let grantAccess = "システム設定 > プライバシーとセキュリティ > 画面収録とシステムオーディオ録音 で Scribe をオンにしてください。オンにしても録音できないときは、Scribe を再起動してください。"
        switch error as? AudioCaptureError {
        case .screenRecordingPermissionDenied, .noDisplayFound, .screenRecordingUnavailable:
            return grantAccess
        default:
            // A grant taken back mid-recording stops the stream with ScreenCaptureKit's own error, not ours.
            let nsError = error as NSError
            if nsError.domain == SCStreamErrorDomain, nsError.code == SCStreamError.Code.userDeclined.rawValue {
                return grantAccess
            }
            return error.localizedDescription
        }
    }

    private func stopRecording(_ reason: StopReason) {
        guard let recording = active else { return }
        active = nil
        if reason == .maxDuration {
            notifier.show(title: "録音を停止しました", body: "録音が 4 時間に達したため、停止して保存します。")
        }

        let earlier = saves
        saves = Task {
            let outcome = await Self.save(recording)
            report(outcome, for: recording.directory)
            await earlier?.value
        }
    }

    /// Mix the recording, mark its directory as a meeting, and start the hook on it.
    private static func save(_ recording: ActiveRecording) async -> SaveOutcome {
        // Mixing a long meeting takes seconds, so it leaves the main actor; nothing else holds the session by now.
        nonisolated(unsafe) let session = recording.session
        let info = recording.info
        let directory = recording.directory
        let hook = recording.hook

        return await Task.detached {
            do {
                let result = try session.finish()
                let meta = MeetingMeta(title: info.title, start: result.startedAt, end: result.endedAt, attendees: info.attendees)
                try meta.encoded().write(to: directory.file(MeetingDirectory.metaFile), options: .atomic)
                guard result.wavPath != nil else { return SaveOutcome.noAudio }

                try ShellCommand.launch(hook, appending: directory.url.path, log: directory.file(MeetingDirectory.hookLogFile))
                return .saved
            } catch {
                return .failed(error.localizedDescription)
            }
        }.value
    }

    private func report(_ outcome: SaveOutcome, for directory: MeetingDirectory) {
        switch outcome {
        case .saved:
            // The hook reports its own outcome as a notice.
            break
        case .noAudio:
            notifier.show(
                title: "録音を保存しませんでした",
                body: "音が小さすぎたため、音声を保存していません。元の録音は \(directory.url.path) に残っています。",
                opening: directory.url
            )
        case .failed(let message):
            Log.error("Could not save the recording in \(directory.url.path): \(message)")
            notifier.show(
                title: "録音を保存できませんでした",
                body: "\(message)\n録音は \(directory.url.path) に残っています。",
                opening: directory.url
            )
        }
    }

    // MARK: - Notices

    private func relay(_ notice: Notice) {
        let meetingsDir = URL(fileURLWithPath: loadConfig().resolvedMeetingsDir)
        let target: URL? = switch notice.kind {
        case .succeeded: notice.url.flatMap(URL.init(string:))
        case .failed: notice.meetingId.map(meetingsDir.appendingPathComponent) ?? meetingsDir
        case .stale: meetingsDir
        }
        notifier.show(title: notice.title, body: notice.body, opening: target)
    }

    /// Runs from the tick and compares wall-clock times, since a timer does not advance while the Mac sleeps.
    private func checkStale(now: Date) {
        if let lastStaleCheck, now.timeIntervalSince(lastStaleCheck) < Self.staleCheckInterval { return }
        lastStaleCheck = now

        let stale = MeetingDirectory.stale(in: URL(fileURLWithPath: loadConfig().resolvedMeetingsDir), now: now)
        guard !stale.isEmpty else { return }
        relay(Notice(
            kind: .stale,
            title: "残っている会議があります",
            body: "7 日以上前の会議が \(stale.count) 件残っています。scribe retry で確認できます。"
        ))
    }

    // MARK: - Setup

    /// Read on every use, so an edited config applies without relaunching the app.
    private func loadConfig() -> ScribeConfig {
        do {
            return try ScribeConfig.load()
        } catch {
            // Recording with the defaults loses less than refusing to record over a typo in the config.
            Log.warning("Could not read the config, using the defaults: \(error.localizedDescription)")
            return ScribeConfig()
        }
    }

    /// Asked at launch, so a missing grant does not fail the first recording of a meeting already under way.
    private func requestCaptureAccess() {
        let config = loadConfig()
        if !config.resolvedNoMic {
            AVCaptureDevice.requestAccess(for: .audio) { @Sendable _ in }
        }
        if !config.resolvedNoSystem, !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
        }
    }
}
