import Foundation
import ScribeKit
import Testing
@testable import scribe

/// Runs the pipeline against real directories, with shell scripts standing in for the user's summarize and upload commands.
@Suite("Meeting Pipeline")
struct MeetingPipelineTests {

    /// A scratch SCRIBE_HOME-like layout: a meetings dir, a prompt, scripts, and a log the scripts append to.
    final class Fixture {
        let root: URL
        let meetingsDir: URL
        let promptPath: URL
        let callLog: URL
        var notices: [Notice] = []
        var transcribeCalls = 0

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("scribe-pipeline-\(UUID().uuidString)")
            meetingsDir = root.appendingPathComponent("meetings")
            promptPath = root.appendingPathComponent("prompt.md")
            callLog = root.appendingPathComponent("calls.log")
            try FileManager.default.createDirectory(at: meetingsDir, withIntermediateDirectories: true)
            try "議事録にまとめて".write(to: promptPath, atomically: true, encoding: .utf8)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        /// An executable script that logs its name, then runs `body`; returns a command string for the config.
        func script(_ name: String, _ body: String) throws -> String {
            let url = root.appendingPathComponent("\(name).sh")
            let source = "#!/bin/sh\necho \(name) >> '\(callLog.path)'\n\(body)\n"
            try source.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return ShellCommand.shellQuoted(url.path)
        }

        var calls: [String] {
            ((try? String(contentsOf: callLog, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }

        func meeting(id: String = "2026-12-15_10-00-00", files: [String: String]) throws -> MeetingDirectory {
            let url = meetingsDir.appendingPathComponent(id)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            for (name, contents) in files {
                try contents.write(to: url.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }
            return MeetingDirectory(url: url)
        }

        func pipeline(
            summarize: [SummarizeCommand]?,
            upload: String?,
            summarizer: String? = nil,
            now: Date = Date()
        ) -> MeetingPipeline {
            MeetingPipeline(
                config: ScribeConfig(meetingsDir: meetingsDir.path, summarize: summarize, upload: upload),
                format: .txt,
                promptPath: promptPath,
                summarizer: summarizer,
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
    static let uploaded = "https://example.com/minutes/1"

    @Test("要約は失敗したコマンドの次で再試行し、最後まで済んだらディレクトリを消す")
    func fallsBackAndDeletes() async throws {
        let fixture = try Fixture()
        let meeting = try fixture.meeting(files: ["meta.json": Self.meta, "transcript.txt": "文字起こし"])
        let pipeline = fixture.pipeline(
            summarize: [
                SummarizeCommand(name: "broken", command: try fixture.script("broken", "exit 1")),
                SummarizeCommand(name: "empty", command: try fixture.script("empty", "cat >/dev/null; echo '  '")),
                SummarizeCommand(name: "working", command: try fixture.script("working", "cat >/dev/null; echo '# 議事録'")),
                SummarizeCommand(name: "unused", command: try fixture.script("unused", "echo unused"))
            ],
            upload: try fixture.script("upload", "echo 'uploading...'; echo '\(Self.uploaded)'")
        )

        try await pipeline.process(meeting)

        #expect(fixture.calls == ["broken", "empty", "working", "upload"])
        #expect(!FileManager.default.fileExists(atPath: meeting.url.path))
        #expect(fixture.transcribeCalls == 0)
        #expect(fixture.notices.map(\.kind) == [.succeeded])
        #expect(fixture.notices.first?.url == Self.uploaded)
        #expect(fixture.notices.first?.body.contains("週次定例") == true)
    }

    @Test("--summarizer で指定した要約コマンドだけを使う")
    func usesNamedSummarizer() async throws {
        let fixture = try Fixture()
        let meeting = try fixture.meeting(files: ["meta.json": Self.meta, "transcript.txt": "文字起こし"])
        let pipeline = fixture.pipeline(
            summarize: [
                SummarizeCommand(name: "first", command: try fixture.script("first", "echo first")),
                SummarizeCommand(name: "second", command: try fixture.script("second", "echo second"))
            ],
            upload: try fixture.script("upload", "echo '\(Self.uploaded)'"),
            summarizer: "second"
        )

        try await pipeline.process(meeting)

        #expect(fixture.calls == ["second", "upload"])
    }

    @Test("知らない名前を --summarizer に渡すと、どれも実行せずに失敗する")
    func rejectsUnknownSummarizer() async throws {
        let fixture = try Fixture()
        let meeting = try fixture.meeting(files: ["meta.json": Self.meta, "transcript.txt": "文字起こし"])
        let pipeline = fixture.pipeline(
            summarize: [SummarizeCommand(name: "first", command: try fixture.script("first", "echo first"))],
            upload: nil,
            summarizer: "missing"
        )

        await #expect(throws: PipelineError.self) { try await pipeline.process(meeting) }
        #expect(fixture.calls.isEmpty)
    }

    @Test("知らない名前の --summarizer は文字起こしの前に断る")
    func rejectsUnknownSummarizerBeforeTranscribing() async throws {
        let fixture = try Fixture()
        let meeting = try fixture.meeting(files: ["meta.json": Self.meta, "audio.wav": ""])
        let pipeline = fixture.pipeline(
            summarize: [SummarizeCommand(name: "first", command: "true")],
            upload: nil,
            summarizer: "missing"
        )

        await #expect(throws: PipelineError.self) { try await pipeline.process(meeting) }
        #expect(fixture.transcribeCalls == 0)
    }

    @Test("summary.md がある会議では --summarizer を確かめずに無視し、アップロードまで進める")
    func ignoresSummarizerOnceSummarized() async throws {
        let fixture = try Fixture()
        let meeting = try fixture.meeting(files: ["meta.json": Self.meta, "transcript.txt": "x", "summary.md": "# 要約"])
        // Neither the name nor a summarize entry exists: checking either would fail the run.
        let pipeline = fixture.pipeline(
            summarize: nil,
            upload: try fixture.script("upload", "echo '\(Self.uploaded)'"),
            summarizer: "missing"
        )

        try await pipeline.process(meeting)

        #expect(fixture.calls == ["upload"])
        #expect(!FileManager.default.fileExists(atPath: meeting.url.path))
    }

    @Test("要約し直したら、前の url.txt が残っていてもアップロードし直す")
    func reuploadsNewSummary() async throws {
        let fixture = try Fixture()
        let meeting = try fixture.meeting(files: [
            "meta.json": Self.meta, "transcript.txt": "x", "url.txt": "https://example.com/minutes/old\n"
        ])
        let pipeline = fixture.pipeline(
            summarize: [SummarizeCommand(name: "working", command: try fixture.script("working", "cat >/dev/null; echo '# 議事録'"))],
            upload: try fixture.script("upload", "echo '\(Self.uploaded)'")
        )

        try await pipeline.process(meeting)

        #expect(fixture.calls == ["working", "upload"])
        #expect(fixture.notices.first?.url == Self.uploaded)
    }

    @Test("要約コマンドは stdin でプロンプト・meta.json・文字起こしを受け取り、末尾の引数で会議ディレクトリを受け取る")
    func summarizerInput() async throws {
        let fixture = try Fixture()
        let captured = fixture.root.appendingPathComponent("stdin.txt")
        let argument = fixture.root.appendingPathComponent("arg.txt")
        let meeting = try fixture.meeting(files: ["meta.json": Self.meta, "transcript.txt": "本日の議題は予算"])
        let command = try fixture.script("capture", "cat > '\(captured.path)'; printf '%s' \"$1\" > '\(argument.path)'; echo summary")
        let pipeline = fixture.pipeline(summarize: [SummarizeCommand(name: "capture", command: command)], upload: nil)

        await #expect(throws: PipelineError.self) { try await pipeline.process(meeting) }

        let stdin = try String(contentsOf: captured, encoding: .utf8)
        #expect(stdin.hasPrefix("議事録にまとめて\n\n## meta.json\n\n```json\n\(Self.meta)\n```\n\n## transcript\n\n本日の議題は予算"))
        #expect(try String(contentsOf: argument, encoding: .utf8) == meeting.url.path)
    }

    @Test("結果のある工程は飛ばす")
    func skipsFinishedStages() async throws {
        let fixture = try Fixture()
        let meeting = try fixture.meeting(files: ["meta.json": Self.meta, "transcript.txt": "x", "summary.md": "# 要約"])
        // No summarize entry at all: reaching that stage would fail the run.
        let pipeline = fixture.pipeline(summarize: nil, upload: try fixture.script("upload", "echo '\(Self.uploaded)'"))

        try await pipeline.process(meeting)

        #expect(fixture.calls == ["upload"])
        #expect(fixture.transcribeCalls == 0)
    }

    @Test("文字起こしは .partial に書き、成功したら設定の形式の名前に置き換える")
    func transcribesIntoPartial() async throws {
        let fixture = try Fixture()
        let meeting = try fixture.meeting(files: ["meta.json": Self.meta, "audio.wav": "", "transcript.txt.partial": "前回の途中"])
        let pipeline = fixture.pipeline(summarize: nil, upload: nil)

        await #expect(throws: PipelineError.self) { try await pipeline.process(meeting) }

        #expect(fixture.transcribeCalls == 1)
        #expect(try String(contentsOf: meeting.file("transcript.txt"), encoding: .utf8) == "文字起こし\n")
        #expect(!meeting.contains("transcript.txt.partial"))
    }

    @Test("アップロードが 0 で終わっても最後の行が URL でなければ、url.txt を書かず削除もしない")
    func rejectsGarbageUploadOutput() async throws {
        let fixture = try Fixture()
        let meeting = try fixture.meeting(files: ["meta.json": Self.meta, "transcript.txt": "x", "summary.md": "# 要約"])
        let pipeline = fixture.pipeline(summarize: nil, upload: try fixture.script("upload", "echo 'Saved: \(Self.uploaded)'"))

        await #expect(throws: PipelineError.self) { try await pipeline.process(meeting) }

        #expect(FileManager.default.fileExists(atPath: meeting.url.path))
        #expect(!meeting.contains("url.txt"))
        #expect(meeting.contains("summary.md"))
    }

    @Test(
        "アップロードの出力から URL を読み取る",
        arguments: [
            ("https://example.com/a\n", "https://example.com/a"),
            ("progress\nhttps://example.com/a\n\n  \n", "https://example.com/a"),
            ("  https://example.com/a  \n", "https://example.com/a"),
            ("done\n", nil),
            ("https://example.com/a\ndone\n", nil),
            ("Saved: https://example.com/a\n", nil),
            // Only a scheme is required, so a log line shaped like one passes; the upload command must not end with such a line.
            ("done:ok\n", "done:ok"),
            ("", nil)
        ] as [(String, String?)]
    )
    func parsesUploadURL(stdout: String, expected: String?) {
        #expect(uploadedURL(from: Data(stdout.utf8)) == expected)
    }

    @Test("失敗したら非ゼロで終わり、ディレクトリを残し、scribe retry <id> を示す通知を出す")
    func failureKeepsDirectoryAndNotifies() async throws {
        let fixture = try Fixture()
        let meeting = try fixture.meeting(files: ["meta.json": Self.meta, "transcript.txt": "x", "summary.md": "# 要約"])
        let pipeline = fixture.pipeline(summarize: nil, upload: try fixture.script("upload", "exit 2"))

        await #expect(throws: PipelineError.self) { try await pipeline.process(meeting) }

        #expect(FileManager.default.fileExists(atPath: meeting.url.path))
        #expect(fixture.notices.map(\.kind) == [.failed])
        #expect(fixture.notices.first?.meetingId == meeting.id)
        #expect(fixture.notices.first?.body.contains("scribe retry \(meeting.id)") == true)
    }

    @Test("meetingsDir の外の会議が失敗したら、通知には scribe process <パス> を示す")
    func failureOutsideMeetingsDirSuggestsProcess() async throws {
        let fixture = try Fixture()
        let url = fixture.root.appendingPathComponent("else where/2026-12-15_10-00-00")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for (name, contents) in ["meta.json": Self.meta, "transcript.txt": "x", "summary.md": "# 要約"] {
            try contents.write(to: url.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let pipeline = fixture.pipeline(summarize: nil, upload: try fixture.script("upload", "exit 2"))

        await #expect(throws: PipelineError.self) { try await pipeline.process(MeetingDirectory(url: url)) }

        let body = fixture.notices.first?.body ?? ""
        #expect(body.contains("scribe process '\(url.path)'"))
        #expect(!body.contains("scribe retry"))
    }

    @Test("空白を含む id の会議が失敗したら、通知の scribe retry は id をクォートする")
    func failureQuotesMeetingID() async throws {
        let fixture = try Fixture()
        let meeting = try fixture.meeting(id: "週次 定例", files: ["meta.json": Self.meta, "transcript.txt": "x", "summary.md": "# 要約"])
        let pipeline = fixture.pipeline(summarize: nil, upload: try fixture.script("upload", "exit 2"))

        await #expect(throws: PipelineError.self) { try await pipeline.process(meeting) }

        #expect(fixture.notices.first?.body.contains("scribe retry '週次 定例'") == true)
    }

    @Test("summarize が未設定なら、設定キーの名前を挙げて失敗する")
    func namesMissingKey() async throws {
        let fixture = try Fixture()
        let meeting = try fixture.meeting(files: ["meta.json": Self.meta, "transcript.txt": "x"])
        let pipeline = fixture.pipeline(summarize: [], upload: nil)

        let error = await #expect(throws: PipelineError.self) { try await pipeline.process(meeting) }
        #expect(error?.localizedDescription.contains("'summarize'") == true)
    }

    @Test("meta.json のないディレクトリは何もせずに断る")
    func refusesNonMeeting() async throws {
        let fixture = try Fixture()
        let meeting = try fixture.meeting(files: ["transcript.txt": "x", "summary.md": "s", "url.txt": "\(Self.uploaded)\n"])
        let pipeline = fixture.pipeline(summarize: nil, upload: nil)

        await #expect(throws: MeetingDirectoryError.self) { try await pipeline.process(meeting) }
        #expect(FileManager.default.fileExists(atPath: meeting.url.path))
    }

    @Test("別の実行がロックを持っていれば、工程を進めず失敗の通知も出さない")
    func refusesWhileLocked() async throws {
        let fixture = try Fixture()
        let meeting = try fixture.meeting(files: ["meta.json": Self.meta, "transcript.txt": "x", "summary.md": "s"])
        let pipeline = fixture.pipeline(summarize: nil, upload: try fixture.script("upload", "echo '\(Self.uploaded)'"))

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
        let meeting = try fixture.meeting(files: ["meta.json": Self.meta, "transcript.txt": "x", "summary.md": "s"])
        let now = try #require(ISO8601DateFormatter().date(from: "2026-12-15T02:00:00Z"))
        let pipeline = fixture.pipeline(summarize: nil, upload: try fixture.script("upload", "echo '\(Self.uploaded)'"), now: now)

        try await pipeline.process(meeting)

        #expect(fixture.notices.map(\.kind) == [.succeeded, .stale])
        #expect(fixture.notices.last?.body.contains("2026-12-01_10-00-00") == true)
    }
}
