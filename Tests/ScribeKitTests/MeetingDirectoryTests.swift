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

    // MARK: - Transcript

    @Test(
        "どれかの形式の文字起こしがあれば、文字起こしは済んでいる",
        arguments: [
            ([], false),
            (["meta.json", "audio.wav"], false),
            (["meta.json", "audio.wav", "transcript.txt.partial"], false),
            (["meta.json", "transcript.txt"], true),
            (["meta.json", "transcript.vtt"], true),
            (["transcript.srt"], true)
        ] as [([String], Bool)]
    )
    func hasTranscript(files: [String], expected: Bool) throws {
        try Self.withTemporaryDirectory { dir in
            let meeting = try Self.makeMeeting(in: dir, id: "2026-12-01_10-00-00", files: Dictionary(uniqueKeysWithValues: files.map { ($0, "x") }))
            #expect(meeting.hasTranscript == expected)
            #expect(meeting.id == "2026-12-01_10-00-00")
        }
    }

    @Test("書き終えた .partial は本来の名前を置き換え、.partial は残らない")
    func commitReplacesPartial() throws {
        try Self.withTemporaryDirectory { dir in
            let meeting = try Self.makeMeeting(in: dir, id: "m", files: ["transcript.txt": "old", "transcript.txt.partial": "new"])
            try MeetingDirectory.commit(partial: meeting.file("transcript.txt.partial"), to: meeting.file("transcript.txt"))
            #expect(try String(contentsOf: meeting.file("transcript.txt"), encoding: .utf8) == "new")
            #expect(!meeting.contains("transcript.txt.partial"))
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
