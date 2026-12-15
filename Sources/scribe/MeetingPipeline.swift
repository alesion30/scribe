import Foundation
import ScribeKit

/// Turns a recorded meeting directory into a summary saved elsewhere, then deletes the directory.
///
/// Everything outside the directory comes in as a value, so tests run it without whisper or `~/.scribe`.
struct MeetingPipeline {
    typealias Transcribe = (_ audio: URL, _ output: URL, _ format: TranscriptFormat) async throws -> Void

    let config: ScribeConfig
    let format: TranscriptFormat
    let promptPath: URL
    /// The one `summarize` entry to use, from `retry --summarizer`; nil tries them all in order.
    let summarizer: String?
    let transcribe: Transcribe
    let notify: (Notice) -> Void
    let now: () -> Date

    /// Run the stages still missing, delete the directory, and tell the user how it went.
    func process(_ meeting: MeetingDirectory) async throws {
        defer { notifyStale() }

        let label = meetingLabel(meeting)
        do {
            let url = try await run(meeting)
            notify(Notice(
                kind: .succeeded,
                title: "Meeting saved",
                body: "\(label) was summarized and uploaded.",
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

    /// Run the stages still missing and return the URL the upload reported.
    func run(_ meeting: MeetingDirectory) async throws -> String {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: meeting.url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw PipelineError.directoryNotFound(meeting.url.path)
        }
        guard meeting.contains(MeetingDirectory.metaFile) else {
            throw MeetingDirectoryError.notAMeeting(meeting.url.path)
        }

        let lock = try MeetingLock(meeting)
        defer { lock.release() }

        if summarizer != nil {
            if meeting.contains(MeetingDirectory.summaryFile) {
                Log.warning("--summarizer is ignored: \(meeting.id) already has \(MeetingDirectory.summaryFile). Delete it to summarize again.")
            } else {
                // Checked up front, so a mistyped name fails now rather than after a long transcription.
                _ = try summarizeCommands()
            }
        }

        while true {
            let stage = meeting.nextStage
            Log.status("[\(meeting.id)] \(stage.rawValue)")
            switch stage {
            case .transcribe:
                try await transcribeStage(meeting)
            case .summarize:
                try summarizeStage(meeting)
            case .upload:
                try uploadStage(meeting)
            case .cleanup:
                // Read back from disk, so a retry that only has the deletion left still reports the URL.
                let url = try String(contentsOf: meeting.file(MeetingDirectory.urlFile), encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                try meeting.removeAfterUpload()
                Log.status("Deleted \(meeting.url.path)")
                return url
            }
        }
    }

    // MARK: - Stages

    private func transcribeStage(_ meeting: MeetingDirectory) async throws {
        guard meeting.contains(MeetingDirectory.audioFile) else {
            throw PipelineError.missingAudio(meeting.file(MeetingDirectory.audioFile).path)
        }
        let output = meeting.file(MeetingDirectory.transcriptFile(format))
        let partial = output.appendingPathExtension("partial")
        try await transcribe(meeting.file(MeetingDirectory.audioFile), partial, format)
        try MeetingDirectory.commit(partial: partial, to: output)
        Log.status("Transcript written to: \(output.path)")
    }

    private func summarizeStage(_ meeting: MeetingDirectory) throws {
        let candidates = try summarizeCommands()
        // A url.txt from before points at the old summary, so the new one has to be uploaded again.
        if meeting.contains(MeetingDirectory.urlFile) {
            try FileManager.default.removeItem(at: meeting.file(MeetingDirectory.urlFile))
        }
        guard let transcript = meeting.existingTranscript(preferring: format) else {
            throw PipelineError.missingTranscript(meeting.url.path)
        }
        let input = summarizeInput(
            prompt: try String(contentsOf: promptPath, encoding: .utf8),
            meta: try String(contentsOf: meeting.file(MeetingDirectory.metaFile), encoding: .utf8),
            transcript: try String(contentsOf: transcript, encoding: .utf8)
        )

        for candidate in candidates {
            Log.status("Summarizing with '\(candidate.name)'...")
            let result = try ShellCommand.run(candidate.command, appending: meeting.url.path, stdin: input)
            guard result.succeeded else {
                Log.warning("Summarizer '\(candidate.name)' failed with exit status \(result.status)")
                continue
            }
            guard let summary = String(bytes: result.stdout, encoding: .utf8),
                  !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                Log.warning("Summarizer '\(candidate.name)' printed no text")
                continue
            }
            try meeting.writeResult(result.stdout, to: MeetingDirectory.summaryFile)
            Log.status("Summary written to: \(meeting.file(MeetingDirectory.summaryFile).path)")
            return
        }
        throw PipelineError.summarizeFailed(candidates.map(\.name))
    }

    private func uploadStage(_ meeting: MeetingDirectory) throws {
        guard let command = config.upload, !command.isEmpty else {
            throw PipelineError.notConfigured("upload")
        }
        let result = try ShellCommand.run(command, appending: meeting.url.path, stdin: nil)
        guard result.succeeded else {
            throw PipelineError.uploadFailed("it exited with status \(result.status)")
        }
        guard let url = uploadedURL(from: result.stdout) else {
            throw PipelineError.uploadFailed("the last line of its output is not a URL")
        }
        try meeting.writeResult(Data("\(url)\n".utf8), to: MeetingDirectory.urlFile)
        Log.status("Uploaded: \(url)")
    }

    /// The `summarize` entries to try, in order.
    private func summarizeCommands() throws -> [SummarizeCommand] {
        guard let entries = config.summarize, !entries.isEmpty else {
            throw PipelineError.notConfigured("summarize")
        }
        guard let summarizer else { return entries }
        guard let entry = entries.first(where: { $0.name == summarizer }) else {
            throw PipelineError.unknownSummarizer(summarizer, known: entries.map(\.name))
        }
        return [entry]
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
            body: "\(stale.count) meeting(s) left for 7 days or more: \(stale.map(\.id).joined(separator: ", ")). Run: scribe retry"
        ))
    }
}

/// What the summarize commands read on stdin: the prompt, then the meeting's metadata and transcript.
func summarizeInput(prompt: String, meta: String, transcript: String) -> Data {
    let fence = "```"
    return Data("""
        \(prompt.trimmingCharacters(in: .newlines))

        ## meta.json

        \(fence)json
        \(meta.trimmingCharacters(in: .newlines))
        \(fence)

        ## transcript

        \(transcript)
        """.utf8)
}

/// The URL an upload command reported: its last non-empty line, when that is an absolute URL.
func uploadedURL(from stdout: Data) -> String? {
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
    case missingTranscript(String)
    case notConfigured(String)
    case unknownSummarizer(String, known: [String])
    case summarizeFailed([String])
    case uploadFailed(String)
    case busy(String)
    case lockFailed(String, String)
    case invalidMeetingID(String)

    var errorDescription: String? {
        switch self {
        case .directoryNotFound(let path):
            return "Meeting directory not found: \(path)"
        case .missingAudio(let path):
            return "No audio to transcribe: \(path) does not exist."
        case .missingTranscript(let path):
            return "No transcript to summarize in \(path)."
        case .notConfigured(let key):
            return "'\(key)' is not set in \(ScribeConfig.scribeHome)/config.json."
        case .unknownSummarizer(let name, let known):
            return "No summarizer named '\(name)' in 'summarize'. Configured: \(known.joined(separator: ", "))."
        case .summarizeFailed(let names):
            return "Every summarizer failed (\(names.joined(separator: ", ")))."
        case .uploadFailed(let reason):
            return "Upload failed: \(reason)."
        case .busy(let id):
            return "Another scribe run is already processing \(id)."
        case .lockFailed(let path, let reason):
            return "Could not lock \(path): \(reason)"
        case .invalidMeetingID(let id):
            return "Invalid meeting id '\(id)': use a directory name from 'scribe retry'."
        }
    }
}
