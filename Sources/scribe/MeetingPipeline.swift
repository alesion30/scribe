import Foundation
import ScribeKit

/// Transcribes a recorded meeting directory, then hands it to the `after` commands in order.
///
/// Everything outside the directory comes in as a value, so tests run it without whisper or `~/.scribe`.
struct MeetingPipeline {
    typealias Transcribe = (_ audio: URL, _ output: URL, _ format: TranscriptFormat) async throws -> Void

    let config: ScribeConfig
    let format: TranscriptFormat
    let transcribe: Transcribe
    let notify: (Notice) -> Void
    let now: () -> Date

    /// Transcribe unless already done, run every `after` command, and tell the user how it went.
    func process(_ meeting: MeetingDirectory) async throws {
        defer { notifyStale() }

        // Read up front: an after command may move or delete the directory.
        let label = meetingLabel(meeting)
        do {
            let url = try await run(meeting)
            notify(Notice(
                kind: .succeeded,
                title: "Meeting processed",
                body: "\(label) was transcribed and its after commands finished.",
                url: url,
                meetingId: meeting.id
            ))
        } catch {
            if Self.warrantsFailureNotice(error) {
                notify(Notice(
                    kind: .failed,
                    title: "Meeting processing failed",
                    body: "\(label): \(error.localizedDescription) Run: \(resumeCommand(for: meeting))",
                    meetingId: meeting.id
                ))
            }
            throw error
        }
    }

    /// Ctrl+C is the user's own doing, and a busy lock means the run holding it reports the outcome.
    private static func warrantsFailureNotice(_ error: Error) -> Bool {
        switch error {
        case is RunAborted, PipelineError.busy: false
        default: true
        }
    }

    /// Transcribe unless already done, then run the `after` commands; returns the URL the last one printed, if any.
    func run(_ meeting: MeetingDirectory) async throws -> String? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: meeting.url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw PipelineError.directoryNotFound(meeting.url.path)
        }
        guard meeting.contains(MeetingDirectory.metaFile) else {
            throw MeetingDirectoryError.notAMeeting(meeting.url.path)
        }

        let lock = try MeetingLock(meeting)
        defer { lock.release() }

        if meeting.hasTranscript {
            Log.status("[\(meeting.id)] transcript already exists; skipping transcription")
        } else {
            Log.status("[\(meeting.id)] transcribe")
            try await writeTranscript(meeting)
        }

        var lastOutput = Data()
        for command in config.after ?? [] {
            Log.status("[\(meeting.id)] after: \(command.name)")
            let result = try ShellCommand.run(command.command, appending: meeting.url.path)
            // Captured to read the URL from, then passed on so it still reaches the terminal or hook.log.
            FileHandle.standardOutput.write(result.stdout)
            guard result.succeeded else {
                throw PipelineError.afterCommandFailed(command.name, status: result.status)
            }
            lastOutput = result.stdout
        }
        // Nothing touches the directory from here on: the last command may have deleted it.
        return openableURL(from: lastOutput)
    }

    private func writeTranscript(_ meeting: MeetingDirectory) async throws {
        guard meeting.contains(MeetingDirectory.audioFile) else {
            throw PipelineError.missingAudio(meeting.file(MeetingDirectory.audioFile).path)
        }
        let output = meeting.file(MeetingDirectory.transcriptFile(format))
        let partial = output.appendingPathExtension("partial")
        try await transcribe(meeting.file(MeetingDirectory.audioFile), partial, format)
        try MeetingDirectory.commit(partial: partial, to: output)
        Log.status("Transcript written to: \(output.path)")
    }

    // MARK: - Notices

    /// `retry` looks only under meetingsDir, so a meeting processed from anywhere else is resumed by its path.
    private func resumeCommand(for meeting: MeetingDirectory) -> String {
        let meetingsDir = URL(fileURLWithPath: config.resolvedMeetingsDir).resolvingSymlinksInPath().path
        let parent = meeting.url.resolvingSymlinksInPath().deletingLastPathComponent().path
        return parent == meetingsDir
            ? "scribe retry \(ShellCommand.shellWord(meeting.id))"
            : "scribe process \(ShellCommand.shellWord(meeting.url.path))"
    }

    private func meetingLabel(_ meeting: MeetingDirectory) -> String {
        let meta = (try? Data(contentsOf: meeting.file(MeetingDirectory.metaFile))).flatMap { try? MeetingMeta.decode(from: $0) }
        return meta?.title.flatMap { $0.isEmpty ? nil : $0 } ?? meeting.id
    }

    private func notifyStale() {
        let stale = MeetingDirectory.stale(in: URL(fileURLWithPath: config.resolvedMeetingsDir), now: now())
        guard !stale.isEmpty else { return }
        notify(Notice(
            kind: .stale,
            title: "Meetings waiting",
            body: "\(stale.count) meeting(s) left for 7 days or more: \(stale.map(\.id).joined(separator: ", ")). "
                + "Run 'scribe retry <id>' or delete them."
        ))
    }
}

/// The URL a finished run opens: the last non-empty line of the last after command's stdout, when that is an absolute URL.
func openableURL(from stdout: Data) -> String? {
    guard let text = String(bytes: stdout, encoding: .utf8) else { return nil }
    let lines = text.split(whereSeparator: \.isNewline)
    guard let last = lines.last(where: { !$0.allSatisfy(\.isWhitespace) }) else { return nil }
    let candidate = last.trimmingCharacters(in: .whitespaces)
    // Without this flag Foundation percent-encodes spaces, and "Saved: https://…" would parse with scheme "Saved".
    guard let url = URL(string: candidate, encodingInvalidCharacters: false), url.scheme != nil else { return nil }
    return candidate
}

/// An exclusive flock on `<dir>/.lock`, so a hook run and a manual retry never work on one meeting at once.
final class MeetingLock {
    private var descriptor: Int32

    init(_ meeting: MeetingDirectory) throws {
        let path = meeting.file(MeetingDirectory.lockFile).path
        descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else {
            throw PipelineError.lockFailed(path, String(cString: strerror(errno)))
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let reason = errno
            close(descriptor)
            if reason == EWOULDBLOCK {
                throw PipelineError.busy(meeting.id)
            }
            throw PipelineError.lockFailed(path, String(cString: strerror(reason)))
        }
    }

    func release() {
        guard descriptor >= 0 else { return }
        close(descriptor)
        descriptor = -1
    }

    deinit { release() }
}

enum PipelineError: LocalizedError {
    case directoryNotFound(String)
    case missingAudio(String)
    case afterCommandFailed(String, status: Int32)
    case busy(String)
    case lockFailed(String, String)
    case invalidMeetingID(String)

    var errorDescription: String? {
        switch self {
        case .directoryNotFound(let path):
            return "Meeting directory not found: \(path)"
        case .missingAudio(let path):
            return "No audio to transcribe: \(path) does not exist."
        case .afterCommandFailed(let name, let status):
            return "The after command '\(name)' failed with exit status \(status)."
        case .busy(let id):
            return "Another scribe run is already processing \(id)."
        case .lockFailed(let path, let reason):
            return "Could not lock \(path): \(reason)"
        case .invalidMeetingID(let id):
            return "Invalid meeting id '\(id)': use a directory name from 'scribe retry'."
        }
    }
}
