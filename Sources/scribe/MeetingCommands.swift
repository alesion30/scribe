import ArgumentParser
import Foundation
import ScribeKit

// MARK: - Process Subcommand

extension Scribe {
    struct ProcessMeeting: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "process",
            abstract: "Transcribe, summarize and upload a meeting directory, then delete it.",
            discussion: """
                Stages whose result file already exists are skipped. \
                On failure the directory is kept; resume it with 'scribe retry <id>'.
                """
        )

        @OptionGroup var global: GlobalOptions

        @Argument(help: "Meeting directory holding meta.json and audio.wav.")
        var directory: String

        mutating func run() async throws {
            let path = (directory as NSString).expandingTildeInPath
            let meeting = MeetingDirectory(url: URL(fileURLWithPath: path))
            try await runPipeline(on: meeting, global: global, summarizer: nil)
        }
    }
}

// MARK: - Retry Subcommand

extension Scribe {
    struct Retry: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Resume a meeting from the stage it stopped at, or list the meetings left behind."
        )

        @OptionGroup var global: GlobalOptions

        @Argument(help: "Meeting id (its directory name under meetingsDir). Omit to list the meetings.")
        var id: String?

        @Option(help: "Use only this entry of 'summarize'.")
        var summarizer: String?

        func validate() throws {
            if id == nil, summarizer != nil {
                throw ValidationError("--summarizer needs a meeting id.")
            }
        }

        mutating func run() async throws {
            guard let id else {
                Log.verbose = global.verbose
                listMeetings(in: URL(fileURLWithPath: try ScribeConfig.load().resolvedMeetingsDir), now: Date())
                return
            }
            // An id is a single directory name, so it can never point outside meetingsDir.
            guard !id.isEmpty, !id.hasPrefix("."), !id.contains("/") else {
                throw PipelineError.invalidMeetingID(id)
            }
            let meetingsDir = URL(fileURLWithPath: try ScribeConfig.load().resolvedMeetingsDir)
            let meeting = MeetingDirectory(url: meetingsDir.appendingPathComponent(id))
            try await runPipeline(on: meeting, global: global, summarizer: summarizer)
        }
    }
}

// MARK: - Helpers

/// Run the pipeline with whisper, the real config and desktop notices.
private func runPipeline(on meeting: MeetingDirectory, global: GlobalOptions, summarizer: String?) async throws {
    let config = try resolveConfig(global: global)
    try DefaultPrompt.install(at: ScribeConfig.promptPath)

    let pipeline = MeetingPipeline(
        config: config.file,
        format: config.format,
        promptPath: URL(fileURLWithPath: ScribeConfig.promptPath),
        summarizer: summarizer,
        transcribe: { audio, output, format in
            let samples = try AudioWriter.readWAV(from: audio.path)
            let writer = try TranscriptWriter(path: output.path, format: format)
            defer { writer.close(announce: false) }
            // A hook writes stderr to a log file, where a progress line redrawn with \r is only noise.
            try await performTranscription(
                samples: samples,
                config: config,
                showProgress: isatty(STDERR_FILENO) != 0,
                onSegment: writer.write
            )
        },
        notify: { $0.post() },
        now: Date.init
    )

    do {
        try await pipeline.process(meeting)
    } catch is RunAborted {
        throw ExitCode.interrupted
    }
}

/// Print the meetings still under `meetingsDir`, with what each is waiting on.
private func listMeetings(in meetingsDir: URL, now: Date) {
    let meetings = MeetingDirectory.all(in: meetingsDir)
    guard !meetings.isEmpty else {
        Log.status("No meetings waiting in \(meetingsDir.path)")
        return
    }

    let idWidth = max(21, (meetings.map(\.id.count).max() ?? 0) + 2)
    print("ID".padding(toLength: idWidth, withPad: " ", startingAt: 0) + "NEXT".padding(toLength: 14, withPad: " ", startingAt: 0) + "AGE")
    for meeting in meetings {
        let next = meeting.contains(MeetingDirectory.metaFile) ? meeting.nextStage.rawValue : "no meta.json"
        let age = meeting.startedAt.map { formatAge(now.timeIntervalSince($0)) } ?? "?"
        print(meeting.id.padding(toLength: idWidth, withPad: " ", startingAt: 0) + next.padding(toLength: 14, withPad: " ", startingAt: 0) + age)
    }
    print("")
    print("Resume one with: scribe retry <id>")
}

/// Render an age as "3d 4h", "4h 12m" or "12m".
func formatAge(_ seconds: TimeInterval) -> String {
    let minutes = max(0, Int(seconds / 60))
    let days = minutes / (24 * 60)
    let hours = (minutes / 60) % 24
    if days > 0 { return "\(days)d \(hours)h" }
    if hours > 0 { return "\(hours)h \(minutes % 60)m" }
    return "\(minutes)m"
}
