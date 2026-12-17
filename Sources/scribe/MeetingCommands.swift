import ArgumentParser
import Foundation
import ScribeKit

// MARK: - Process Subcommand

extension Scribe {
    struct ProcessMeeting: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "process",
            abstract: "Transcribe a meeting directory, then run the 'after' commands on it.",
            discussion: """
                Transcription is skipped when a transcript already exists. The 'after' commands always run, \
                in order, and the run stops at the first that fails. scribe never deletes the directory; \
                resume a failed run with 'scribe retry <id>'.
                """
        )

        @OptionGroup var global: GlobalOptions

        @Argument(help: "Meeting directory holding meta.json and audio.wav.")
        var directory: String

        mutating func run() async throws {
            let path = (directory as NSString).expandingTildeInPath
            let meeting = MeetingDirectory(url: URL(fileURLWithPath: path))
            try await runPipeline(on: meeting, global: global)
        }
    }
}

// MARK: - Retry Subcommand

extension Scribe {
    struct Retry: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Process a meeting under meetingsDir again, or list the meetings there."
        )

        @OptionGroup var global: GlobalOptions

        @Argument(help: "Meeting id (its directory name under meetingsDir). Omit to list the meetings.")
        var id: String?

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
            try await runPipeline(on: meeting, global: global)
        }
    }
}

// MARK: - Helpers

/// Run the pipeline with whisper, the real config and desktop notices.
private func runPipeline(on meeting: MeetingDirectory, global: GlobalOptions) async throws {
    let config = try resolveConfig(global: global)

    let pipeline = MeetingPipeline(
        config: config.file,
        format: config.format,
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

/// Print the meetings still under `meetingsDir`, with what a retry would start from.
private func listMeetings(in meetingsDir: URL, now: Date) {
    let meetings = MeetingDirectory.all(in: meetingsDir)
    guard !meetings.isEmpty else {
        Log.status("No meetings waiting in \(meetingsDir.path)")
        return
    }

    let idWidth = max(21, (meetings.map(\.id.count).max() ?? 0) + 2)
    print("ID".padding(toLength: idWidth, withPad: " ", startingAt: 0) + "NEXT".padding(toLength: 14, withPad: " ", startingAt: 0) + "AGE")
    for meeting in meetings {
        let next = !meeting.contains(MeetingDirectory.metaFile) ? "no meta.json" : meeting.hasTranscript ? "after" : "transcribe"
        let age = meeting.startedAt.map { formatAge(now.timeIntervalSince($0)) } ?? "?"
        print(meeting.id.padding(toLength: idWidth, withPad: " ", startingAt: 0) + next.padding(toLength: 14, withPad: " ", startingAt: 0) + age)
    }
    print("")
    print("Process one again with: scribe retry <id>")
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
