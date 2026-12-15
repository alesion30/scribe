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

/// A step of the pipeline that turns a recorded meeting into a saved summary.
package enum MeetingStage: String, CaseIterable, Sendable {
    case transcribe
    case summarize
    case upload
    case cleanup

    /// The stage still to run, given the file names present in the meeting directory.
    package static func next(present: Set<String>) -> MeetingStage {
        // cleanup has no result file, so it is where every directory with all results ends up.
        allCases.first { stage in !stage.resultFiles.contains { present.contains($0) } } ?? .cleanup
    }

    /// Any one of these files existing means the stage is done.
    var resultFiles: [String] {
        switch self {
        case .transcribe: TranscriptFormat.allCases.map(MeetingDirectory.transcriptFile)
        case .summarize: [MeetingDirectory.summaryFile]
        case .upload: [MeetingDirectory.urlFile]
        case .cleanup: []
        }
    }
}

/// `<meetingsDir>/<id>/`, where each pipeline stage leaves its result as a file.
package struct MeetingDirectory: Equatable, Sendable {
    package static let metaFile = "meta.json"
    package static let audioFile = "audio.wav"
    package static let summaryFile = "summary.md"
    package static let urlFile = "url.txt"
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

    package var presentFiles: Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? [])
    }

    package var nextStage: MeetingStage {
        MeetingStage.next(present: presentFiles)
    }

    /// The transcript already written, preferring `format` when more than one exists.
    package func existingTranscript(preferring format: TranscriptFormat) -> URL? {
        let present = presentFiles
        let order = [format] + TranscriptFormat.allCases.filter { $0 != format }
        return order.map(Self.transcriptFile).first { present.contains($0) }.map(file)
    }

    /// When the meeting started: `meta.json` if it parses, else when the directory was created.
    package var startedAt: Date? {
        if let data = try? Data(contentsOf: file(Self.metaFile)), let meta = try? MeetingMeta.decode(from: data) {
            return meta.start
        }
        return (try? FileManager.default.attributesOfItem(atPath: url.path))?[.creationDate] as? Date
    }

    /// Remove the directory once its upload is recorded; refuses anything that is not a finished meeting.
    package func removeAfterUpload() throws {
        guard contains(Self.metaFile) else { throw MeetingDirectoryError.notAMeeting(url.path) }
        guard contains(Self.urlFile) else { throw MeetingDirectoryError.notUploaded(url.path) }
        try FileManager.default.removeItem(at: url)
    }

    /// Write `data` to `<name>.partial` and rename it into place, so a crash never leaves a result file half written.
    package func writeResult(_ data: Data, to name: String) throws {
        let partial = file("\(name).partial")
        try data.write(to: partial)
        try Self.commit(partial: partial, to: file(name))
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
    case notUploaded(String)

    package var errorDescription: String? {
        switch self {
        case .notAMeeting(let path):
            return "Not a meeting directory (no \(MeetingDirectory.metaFile)): \(path)"
        case .notUploaded(let path):
            return "Refusing to delete \(path): no \(MeetingDirectory.urlFile), so the meeting was never saved elsewhere"
        }
    }
}
