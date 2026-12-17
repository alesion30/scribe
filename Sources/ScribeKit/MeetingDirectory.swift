import Foundation

/// Contents of `meta.json`, the file that marks a directory as a meeting.
package struct MeetingMeta: Codable, Equatable, Sendable {
    package var title: String?
    package var start: Date
    package var end: Date
    package var attendees: [String]

    package init(title: String?, start: Date, end: Date, attendees: [String]) {
        self.title = title
        self.start = start
        self.end = end
        self.attendees = attendees
    }

    // Written by hand so a missing title is an explicit null, as the file format says, not an absent key.
    package func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(title, forKey: .title)
        try container.encode(start, forKey: .start)
        try container.encode(end, forKey: .end)
        try container.encode(attendees, forKey: .attendees)
    }

    package static func decode(from data: Data) throws -> MeetingMeta {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(MeetingMeta.self, from: data)
    }

    package func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

/// `<meetingsDir>/<id>/`: one recorded meeting, its transcript, and whatever the after commands leave there.
package struct MeetingDirectory: Equatable, Sendable {
    package static let metaFile = "meta.json"
    package static let audioFile = "audio.wav"
    package static let hookLogFile = "hook.log"
    package static let lockFile = ".lock"

    package static func transcriptFile(_ format: TranscriptFormat) -> String {
        "transcript.\(format.rawValue)"
    }

    package let url: URL

    package init(url: URL) {
        self.url = url.standardizedFileURL
    }

    /// The recording start time the directory is named after.
    package var id: String { url.lastPathComponent }

    package func file(_ name: String) -> URL {
        url.appendingPathComponent(name)
    }

    package func contains(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: file(name).path)
    }

    /// A transcript in any format counts, so changing `format` does not transcribe a meeting again.
    package var hasTranscript: Bool {
        TranscriptFormat.allCases.contains { contains(Self.transcriptFile($0)) }
    }

    /// When the meeting started: `meta.json` if it parses, else when the directory was created.
    package var startedAt: Date? {
        if let data = try? Data(contentsOf: file(Self.metaFile)), let meta = try? MeetingMeta.decode(from: data) {
            return meta.start
        }
        return (try? FileManager.default.attributesOfItem(atPath: url.path))?[.creationDate] as? Date
    }

    /// Rename a finished `.partial` file over its final name.
    package static func commit(partial: URL, to destination: URL) throws {
        // rename(2) replaces an existing destination atomically; FileManager.moveItem refuses to.
        guard rename(partial.path, destination.path) == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSFilePathErrorKey: destination.path,
                NSUnderlyingErrorKey: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            ])
        }
    }

    /// Every meeting directory under `meetingsDir`, oldest id first. A missing `meetingsDir` holds none.
    package static func all(in meetingsDir: URL) -> [MeetingDirectory] {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: meetingsDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return entries
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map(MeetingDirectory.init(url:))
            .sorted { $0.id < $1.id }
    }

    /// Meetings left behind for `maxAge` or longer as of `now`.
    package static func stale(
        in meetingsDir: URL,
        now: Date,
        maxAge: TimeInterval = MeetingDirectory.staleAge
    ) -> [MeetingDirectory] {
        all(in: meetingsDir).filter { meeting in
            guard let startedAt = meeting.startedAt else { return false }
            return now.timeIntervalSince(startedAt) >= maxAge
        }
    }

    package static let staleAge: TimeInterval = 7 * 24 * 60 * 60

    /// `yyyy-MM-dd_HH-mm-ss` of the recording start, used for both meeting ids and recording file names.
    package static func id(startedAt: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return formatter.string(from: startedAt)
    }
}

package enum MeetingDirectoryError: LocalizedError {
    case notAMeeting(String)

    package var errorDescription: String? {
        switch self {
        case .notAMeeting(let path):
            return "Not a meeting directory (no \(MeetingDirectory.metaFile)): \(path)"
        }
    }
}
