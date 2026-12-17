import Foundation
import ScribeKit
import Testing
@testable import scribe

/// Runs the pipeline against real directories, with shell scripts standing in for the user's after commands.
@Suite("Meeting Pipeline")
struct MeetingPipelineTests {

    /// A scratch SCRIBE_HOME-like layout: a meetings dir, scripts, and a log the scripts append to.
    final class Fixture {
        let root: URL
        let meetingsDir: URL
        let callLog: URL
        var notices: [Notice] = []
        var transcribeCalls = 0

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("scribe-pipeline-\(UUID().uuidString)")
            meetingsDir = root.appendingPathComponent("meetings")
            callLog = root.appendingPathComponent("calls.log")
            try FileManager.default.createDirectory(at: meetingsDir, withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        /// An after command running a script that logs its name and the argument it got, then runs `body`.
        func command(_ name: String, _ body: String = ":") throws -> AfterCommand {
            let url = root.appendingPathComponent("\(name).sh")
            let source = "#!/bin/sh\necho \"\(name) $1\" >> '\(callLog.path)'\n\(body)\n"
            try source.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return AfterCommand(name: name, command: ShellCommand.shellQuoted(url.path))
        }

        var calls: [String] {
            ((try? String(contentsOf: callLog, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }

        func meeting(id: String = "2026-12-15_10-00-00", files: [String: String]) throws -> MeetingDirectory {
            try meeting(at: meetingsDir.appendingPathComponent(id), files: files)
        }

        func meeting(at url: URL, files: [String: String]) throws -> MeetingDirectory {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            for (name, contents) in files {
                try contents.write(to: url.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }
            return MeetingDirectory(url: url)
        }

        func pipeline(after: [AfterCommand]?, now: Date = Date()) -> MeetingPipeline {
            MeetingPipeline(
                config: ScribeConfig(meetingsDir: meetingsDir.path, after: after),
                format: .txt,
                transcribe: { [self] _, output, _ in
                    transcribeCalls += 1
                    try "文字起こし\n".write(to: output, atomically: false, encoding: .utf8)
                },
                notify: { [self] in notices.append($0) },
                now: { now }
            )
        }
    }

    static let meta = #"{"title":"週次定例","start":"2026-12-15T01:00:00Z","end":"2026-12-15T01:30:00Z","attendees":[]}"#
    static let saved = "https://example.com/minutes/1"

    // MARK: - After commands

    @Test("文字起こしのあと after を上から順に、会議ディレクトリを最後の引数にして実行する")
    func runsAfterCommandsInOrder() async throws {
        let fixture = try Fixture()
        let meeting = try fixture.meeting(files: ["meta.json": Self.meta, "audio.wav": ""])
        let pipeline = fixture.pipeline(after: [
            try fixture.command("summarize", "cat \"$1/transcript.txt\" > \"$1/summary.md\""),
            try fixture.command("save", "test -f \"$1/summary.md\" && echo 'saving...' && echo '\(Self.saved)'")
        ])

        try await pipeline.process(meeting)

        #expect(fixture.transcribeCalls == 1)
        #expect(fixture.calls == ["summarize \(meeting.url.path)", "save \(meeting.url.path)"])
        #expect(fixture.notices.map(\.kind) == [.succeeded])
        #expect(fixture.notices.first?.url == Self.saved)
        #expect(fixture.notices.first?.body.contains("週次定例") == true)
        // scribe leaves the directory alone; deleting it is up to the after commands.
        #expect(meeting.contains("summary.md"))
        #expect(meeting.contains("transcript.txt"))
    }

    @Test("文字起こしが済んでいれば飛ばし、after は最初から全部実行し直す")
    func retryRunsEveryAfterCommandAgain() async throws {
        let fixture = try Fixture()
        let meeting = try fixture.meeting(files: ["meta.json": Self.meta, "transcript.srt": "x", "summary.md": "前回の要約"])
        let pipeline = fixture.pipeline(after: [try fixture.command("first"), try fixture.command("second")])

        try await pipeline.process(meeting)

        #expect(fixture.transcribeCalls == 0)
        #expect(fixture.calls.map { $0.split(separator: " ")[0] } == ["first", "second"])
    }

    @Test("失敗した after で止まり、残りは実行せず、名前と scribe retry <id> を示す通知を出す")
    func stopsAtFailingCommand() async throws {
        let fixture = try Fixture()
        let meeting = try fixture.meeting(files: ["meta.json": Self.meta, "transcript.txt": "x"])
        let pipeline = fixture.pipeline(after: [
            try fixture.command("summarize", "exit 2"),
            try fixture.command("save", "echo '\(Self.saved)'")
        ])

        let error = await #expect(throws: PipelineError.self) { try await pipeline.process(meeting) }

        #expect(error?.localizedDescription.contains("'summarize'") == true)
        #expect(fixture.calls.map { $0.split(separator: " ")[0] } == ["summarize"])
        #expect(FileManager.default.fileExists(atPath: meeting.url.path))
        #expect(fixture.notices.map(\.kind) == [.failed])
        #expect(fixture.notices.first?.meetingId == meeting.id)
        let body = fixture.notices.first?.body ?? ""
        #expect(body.contains("'summarize'"))
        #expect(body.contains("scribe retry \(meeting.id)"))
    }

    @Test("最後の after の最後の行が URL でなければ、開くものなしで完了を通知する")
    func succeedsWithoutURL() async throws {
        let fixture = try Fixture()
        let meeting = try fixture.meeting(files: ["meta.json": Self.meta, "transcript.txt": "x"])
        // Only the last command counts: an earlier one printing a URL does not make the notice open it.
        let pipeline = fixture.pipeline(after: [
            try fixture.command("save", "echo '\(Self.saved)'"),
            try fixture.command("notify", "echo 'Saved: \(Self.saved)'")
        ])

        try await pipeline.process(meeting)

        #expect(fixture.notices.map(\.kind) == [.succeeded])
        #expect(fixture.notices.first?.url == nil)
    }

    @Test("最後の after が会議ディレクトリを消しても、成功として通知する")
    func toleratesDeletedDirectory() async throws {
        let fixture = try Fixture()
        let meeting = try fixture.meeting(files: ["meta.json": Self.meta, "transcript.txt": "x"])
        let pipeline = fixture.pipeline(after: [try fixture.command("save", "rm -rf \"$1\"; echo '\(Self.saved)'")])

        try await pipeline.process(meeting)

        #expect(!FileManager.default.fileExists(atPath: meeting.url.path))
        #expect(fixture.notices.map(\.kind) == [.succeeded])
        #expect(fixture.notices.first?.url == Self.saved)
        // The title comes from meta.json, read before the command removed it.
        #expect(fixture.notices.first?.body.contains("週次定例") == true)
    }

    @Test("after が未設定なら、文字起こしだけで完了を通知する")
    func transcribesWithoutAfterCommands() async throws {
        let fixture = try Fixture()
        let meeting = try fixture.meeting(files: ["meta.json": Self.meta, "audio.wav": "", "transcript.txt.partial": "前回の途中"])
        let pipeline = fixture.pipeline(after: nil)

        try await pipeline.process(meeting)

        #expect(fixture.transcribeCalls == 1)
        #expect(try String(contentsOf: meeting.file("transcript.txt"), encoding: .utf8) == "文字起こし\n")
        #expect(!meeting.contains("transcript.txt.partial"))
        #expect(fixture.notices.map(\.kind) == [.succeeded])
        #expect(fixture.notices.first?.url == nil)
    }

    @Test(
        "最後の after の出力から、開く URL を読み取る",
        arguments: [
            ("https://example.com/a\n", "https://example.com/a"),
            ("progress\nhttps://example.com/a\n\n  \n", "https://example.com/a"),
            ("  https://example.com/a  \n", "https://example.com/a"),
            ("file:///Users/me/minutes.md\n", "file:///Users/me/minutes.md"),
            ("done\n", nil),
            ("https://example.com/a\ndone\n", nil),
            ("Saved: https://example.com/a\n", nil),
            // Only a scheme is required, so a log line shaped like one passes; a command must not end with such a line.
            ("done:ok\n", "done:ok"),
            ("", nil)
        ] as [(String, String?)]
    )
    func parsesOpenableURL(stdout: String, expected: String?) {
        #expect(openableURL(from: Data(stdout.utf8)) == expected)
    }

    // MARK: - Failure notices

    @Test("meetingsDir の外の会議が失敗したら、通知には scribe process <パス> を示す")
    func failureOutsideMeetingsDirSuggestsProcess() async throws {
        let fixture = try Fixture()
        let url = fixture.root.appendingPathComponent("else where/2026-12-15_10-00-00")
        let meeting = try fixture.meeting(at: url, files: ["meta.json": Self.meta, "transcript.txt": "x"])
        let pipeline = fixture.pipeline(after: [try fixture.command("save", "exit 2")])

        await #expect(throws: PipelineError.self) { try await pipeline.process(meeting) }

        let body = fixture.notices.first?.body ?? ""
        #expect(body.contains("scribe process '\(url.path)'"))
        #expect(!body.contains("scribe retry"))
    }

    @Test("空白を含む id の会議が失敗したら、通知の scribe retry は id をクォートする")
    func failureQuotesMeetingID() async throws {
        let fixture = try Fixture()
        let meeting = try fixture.meeting(id: "週次 定例", files: ["meta.json": Self.meta, "transcript.txt": "x"])
        let pipeline = fixture.pipeline(after: [try fixture.command("save", "exit 2")])

        await #expect(throws: PipelineError.self) { try await pipeline.process(meeting) }

        #expect(fixture.notices.first?.body.contains("scribe retry '週次 定例'") == true)
    }

    // MARK: - Guards

    @Test("meta.json のないディレクトリは何もせずに断る")
    func refusesNonMeeting() async throws {
        let fixture = try Fixture()
        let meeting = try fixture.meeting(files: ["transcript.txt": "x"])
        let pipeline = fixture.pipeline(after: [try fixture.command("save")])

        await #expect(throws: MeetingDirectoryError.self) { try await pipeline.process(meeting) }
        #expect(fixture.calls.isEmpty)
    }

    @Test("別の実行がロックを持っていれば、after を実行せず失敗の通知も出さない")
    func refusesWhileLocked() async throws {
        let fixture = try Fixture()
        let meeting = try fixture.meeting(files: ["meta.json": Self.meta, "transcript.txt": "x"])
        let pipeline = fixture.pipeline(after: [try fixture.command("save")])

        let held = try MeetingLock(meeting)
        defer { held.release() }

        await #expect(throws: PipelineError.self) { try await pipeline.process(meeting) }
        #expect(fixture.calls.isEmpty)
        #expect(fixture.notices.isEmpty)
    }

    @Test("7 日以上残っている会議があれば、実行のあとで通知する")
    func notifiesStaleMeetings() async throws {
        let fixture = try Fixture()
        _ = try fixture.meeting(id: "2026-12-01_10-00-00", files: [
            "meta.json": #"{"title":null,"start":"2026-12-01T01:00:00Z","end":"2026-12-01T02:00:00Z","attendees":[]}"#
        ])
        let meeting = try fixture.meeting(files: ["meta.json": Self.meta, "transcript.txt": "x"])
        let now = try #require(ISO8601DateFormatter().date(from: "2026-12-15T02:00:00Z"))
        let pipeline = fixture.pipeline(after: [try fixture.command("save")], now: now)

        try await pipeline.process(meeting)

        #expect(fixture.notices.map(\.kind) == [.succeeded, .stale])
        #expect(fixture.notices.last?.body.contains("2026-12-01_10-00-00") == true)
    }
}
