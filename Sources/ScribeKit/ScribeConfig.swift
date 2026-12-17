import Foundation

/// Configuration for the scribe CLI tool.
/// All properties are optional; built-in defaults are used for any missing values.
package struct ScribeConfig: Codable, Equatable, Sendable {
    package var model: String?
    package var language: String?
    package var recordingDir: String?
    package var noMic: Bool?
    package var noSystem: Bool?
    package var format: TranscriptFormat?
    package var vad: Bool?
    package var chunkLength: Double?
    package var meetingsDir: String?
    package var hook: String?
    package var after: [AfterCommand]?

    enum CodingKeys: String, CodingKey {
        case model
        case language
        case recordingDir
        case noMic
        case noSystem
        case format
        case vad
        case chunkLength
        case meetingsDir
        case hook
        case after
    }

    package init(
        model: String? = nil,
        language: String? = nil,
        recordingDir: String? = nil,
        noMic: Bool? = nil,
        noSystem: Bool? = nil,
        format: TranscriptFormat? = nil,
        vad: Bool? = nil,
        chunkLength: Double? = nil,
        meetingsDir: String? = nil,
        hook: String? = nil,
        after: [AfterCommand]? = nil
    ) {
        self.model = model
        self.language = language
        self.recordingDir = recordingDir
        self.noMic = noMic
        self.noSystem = noSystem
        self.format = format
        self.vad = vad
        self.chunkLength = chunkLength
        self.meetingsDir = meetingsDir
        self.hook = hook
        self.after = after
    }

    // MARK: - Defaults

    package static let defaultModel = "large-v3-turbo"
    package static let defaultLanguage = "auto"
    package static let defaultFormat = TranscriptFormat.txt
    package static let defaultVAD = true
    package static let defaultChunkLength: Double = 600
    package static let defaultHook = "scribe process"

    package var resolvedModel: String { model ?? Self.defaultModel }
    package var resolvedLanguage: String { language ?? Self.defaultLanguage }
    package var resolvedNoMic: Bool { noMic ?? false }
    package var resolvedNoSystem: Bool { noSystem ?? false }
    package var resolvedFormat: TranscriptFormat { format ?? Self.defaultFormat }
    package var resolvedVAD: Bool { vad ?? Self.defaultVAD }
    package var resolvedChunkLength: Double { chunkLength ?? Self.defaultChunkLength }
    package var resolvedHook: String { hook ?? Self.defaultHook }

    // MARK: - Directories

    /// Base directory for scribe data. Respects SCRIBE_HOME env var, defaults to ~/.scribe.
    package static var scribeHome: String {
        if let env = ProcessInfo.processInfo.environment["SCRIBE_HOME"], !env.isEmpty {
            return (env as NSString).expandingTildeInPath
        }
        return (NSHomeDirectory() as NSString).appendingPathComponent(".scribe")
    }

    /// Directory where whisper models are stored.
    package static var modelsDir: String {
        (scribeHome as NSString).appendingPathComponent("models")
    }

    /// Directory where recordings are stored. Can be overridden by config.
    package static var recordingsDir: String {
        let config = (try? Self.load()) ?? ScribeConfig()
        return config.resolvedRecordingsDir
    }

    /// Resolved recordings directory for this config instance.
    package var resolvedRecordingsDir: String {
        if let dir = recordingDir, !dir.isEmpty {
            return (dir as NSString).expandingTildeInPath
        }
        return (Self.scribeHome as NSString).appendingPathComponent("recordings")
    }

    /// Resolved directory holding one subdirectory per meeting.
    package var resolvedMeetingsDir: String {
        if let dir = meetingsDir, !dir.isEmpty {
            return (dir as NSString).expandingTildeInPath
        }
        return (Self.scribeHome as NSString).appendingPathComponent("meetings")
    }

    // MARK: - Loading

    /// Load configuration from scribeHome/config.json.
    /// Returns a default (empty) config if the file does not exist.
    package static func load() throws -> ScribeConfig {
        let configPath = (scribeHome as NSString).appendingPathComponent("config.json")
        let fm = FileManager.default

        guard fm.fileExists(atPath: configPath) else {
            Log.debug("No config file at \(configPath), using defaults")
            return ScribeConfig()
        }

        Log.debug("Loading config from \(configPath)")
        let data = try Data(contentsOf: URL(fileURLWithPath: configPath))
        let decoder = JSONDecoder()
        let config = try decoder.decode(ScribeConfig.self, from: data)
        Log.debug("Config loaded: model=\(config.resolvedModel), language=\(config.resolvedLanguage), format=\(config.resolvedFormat.rawValue)")
        return config
    }

    // MARK: - Directory Setup

    /// Create scribeHome, models, and recordings directories if they don't exist.
    package func ensureDirectories() throws {
        let fm = FileManager.default
        let dirs = [Self.scribeHome, Self.modelsDir, resolvedRecordingsDir]

        for dir in dirs where !fm.fileExists(atPath: dir) {
            Log.debug("Creating directory: \(dir)")
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }
    }
}

/// One entry of `after`: a shell command run on a transcribed meeting, and the name logs and notices call it by.
package struct AfterCommand: Codable, Equatable, Sendable {
    package var name: String
    package var command: String

    package init(name: String, command: String) {
        self.name = name
        self.command = command
    }
}
