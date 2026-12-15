import Foundation
import Testing
@testable import ScribeKit

@Suite("Meeting Directory")
struct MeetingDirectoryTests {

    static func withTemporaryDirectory<T>(_ body: (URL) throws -> T) rethrows -> T {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("scribe-meetings-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        return try body(dir)
    }

    static func makeMeeting(in parent: URL, id: String, files: [String: String]) throws -> MeetingDirectory {
        let url = parent.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for (name, contents) in files {
            try contents.write(to: url.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        return MeetingDirectory(url: url)
    }

    static func metaJSON(start: Date) throws -> String {
        let meta = MeetingMeta(title: "定例", start: start, end: start.addingTimeInterval(1800), attendees: [])
        return try #require(String(bytes: try meta.encoded(), encoding: .utf8))
    }

    // MARK: - Stages

    @Test(
        "次の工程は、結果のファイルがまだない最初の工程になる",
        arguments: [
            ([], MeetingStage.transcribe),
            (["meta.json", "audio.wav"], .transcribe),
            (["meta.json", "audio.wav", "transcript.txt.partial"], .transcribe),
            (["meta.json", "transcript.txt"], .summarize),
            (["meta.json", "transcript.vtt"], .summarize),
            (["meta.json", "transcript.txt", "summary.md.partial"], .summarize),
            (["meta.json", "transcript.srt", "summary.md"], .upload),
            (["meta.json", "transcript.txt", "summary.md", "url.txt"], .cleanup),
            // Order matters: a summary without a transcript does not let transcription be skipped.
            (["meta.json", "summary.md", "url.txt"], .transcribe)
        ] as [([String], MeetingStage)]
    )
    func nextStage(files: [String], expected: MeetingStage) {
        #expect(MeetingStage.next(present: Set(files)) == expected)
    }

    @Test("ディレクトリの中身から次の工程を読み取る")
    func nextStageFromDisk() throws {
        try Self.withTemporaryDirectory { dir in
            let meeting = try Self.makeMeeting(in: dir, id: "2026-12-01_10-00-00", files: ["meta.json": "{}", "transcript.txt": "x"])
            #expect(meeting.nextStage == .summarize)
            #expect(meeting.id == "2026-12-01_10-00-00")
        }
    }

    @Test("複数の文字起こしがあれば設定の形式を優先して選ぶ")
    func existingTranscriptPrefersFormat() throws {
        try Self.withTemporaryDirectory { dir in
            let meeting = try Self.makeMeeting(in: dir, id: "m", files: ["transcript.txt": "a", "transcript.srt": "b"])
            #expect(meeting.existingTranscript(preferring: .srt)?.lastPathComponent == "transcript.srt")
            #expect(meeting.existingTranscript(preferring: .vtt)?.lastPathComponent == "transcript.txt")
        }
    }

    // MARK: - Deletion guard

    @Test("meta.json がなければ url.txt があっても削除しない")
    func refusesWithoutMeta() throws {
        try Self.withTemporaryDirectory { dir in
            let meeting = try Self.makeMeeting(in: dir, id: "m", files: ["url.txt": "https://example.com/x\n", "summary.md": "s"])
            #expect(throws: MeetingDirectoryError.self) { try meeting.removeAfterUpload() }
            #expect(FileManager.default.fileExists(atPath: meeting.url.path))
        }
    }

    @Test("url.txt がなければ削除しない")
    func refusesWithoutURL() throws {
        try Self.withTemporaryDirectory { dir in
            let meeting = try Self.makeMeeting(in: dir, id: "m", files: ["meta.json": "{}", "summary.md": "s"])
            #expect(throws: MeetingDirectoryError.self) { try meeting.removeAfterUpload() }
            #expect(FileManager.default.fileExists(atPath: meeting.url.path))
        }
    }

    @Test("meta.json と url.txt がそろえば削除する")
    func removesFinishedMeeting() throws {
        try Self.withTemporaryDirectory { dir in
            let meeting = try Self.makeMeeting(in: dir, id: "m", files: ["meta.json": "{}", "url.txt": "https://example.com/x\n"])
            try meeting.removeAfterUpload()
            #expect(!FileManager.default.fileExists(atPath: meeting.url.path))
        }
    }

    // MARK: - Results

    @Test("結果は .partial を経て置き換えられ、.partial は残らない")
    func writeResultReplaces() throws {
        try Self.withTemporaryDirectory { dir in
            let meeting = try Self.makeMeeting(in: dir, id: "m", files: ["summary.md": "old", "summary.md.partial": "crashed"])
            try meeting.writeResult(Data("new".utf8), to: "summary.md")
            #expect(try String(contentsOf: meeting.file("summary.md"), encoding: .utf8) == "new")
            #expect(!meeting.contains("summary.md.partial"))
        }
    }

    // MARK: - Stale meetings

    @Test("meta.json の開始時刻から 7 日以上経ったものを古いとみなす")
    func staleByMetaStart() throws {
        try Self.withTemporaryDirectory { dir in
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let day: TimeInterval = 24 * 60 * 60
            _ = try Self.makeMeeting(in: dir, id: "old", files: ["meta.json": Self.metaJSON(start: now - 7 * day)])
            _ = try Self.makeMeeting(in: dir, id: "recent", files: ["meta.json": Self.metaJSON(start: now - 6 * day)])

            #expect(MeetingDirectory.stale(in: dir, now: now).map(\.id) == ["old"])
        }
    }

    @Test("meta.json がなければディレクトリの作成日時で判定する")
    func staleByCreationDate() throws {
        try Self.withTemporaryDirectory { dir in
            _ = try Self.makeMeeting(in: dir, id: "crashed", files: ["audio.mic.wav": ""])

            #expect(MeetingDirectory.stale(in: dir, now: Date()).isEmpty)
            #expect(MeetingDirectory.stale(in: dir, now: Date() + 8 * 24 * 60 * 60).map(\.id) == ["crashed"])
        }
    }

    @Test("meetingsDir がなければ会議は 0 件")
    func missingMeetingsDir() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("scribe-none-\(UUID().uuidString)")
        #expect(MeetingDirectory.all(in: missing).isEmpty)
    }

    // MARK: - meta.json

    @Test("meta.json は ISO 8601 の日時で往復し、title がなければ null を書く")
    func metaRoundTrip() throws {
        let meta = MeetingMeta(
            title: nil,
            start: Date(timeIntervalSince1970: 1_800_000_000),
            end: Date(timeIntervalSince1970: 1_800_003_600),
            attendees: ["a@example.com"]
        )
        let json = try #require(String(bytes: try meta.encoded(), encoding: .utf8))
        #expect(json.contains("\"title\" : null"))
        #expect(json.contains("\"start\" : \"2027-01-15T08:00:00Z\""))
        #expect(try MeetingMeta.decode(from: Data(json.utf8)) == meta)
    }

    @Test("id は録音の開始時刻を yyyy-MM-dd_HH-mm-ss で表す")
    func idFormat() throws {
        let components = DateComponents(calendar: .current, year: 2026, month: 12, day: 15, hour: 9, minute: 5, second: 7)
        let date = try #require(components.date)
        #expect(MeetingDirectory.id(startedAt: date) == "2026-12-15_09-05-07")
    }
}
