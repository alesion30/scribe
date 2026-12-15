import Foundation
import os

/// Lightweight logging utility for scribe CLI.
/// Verbose output goes to stderr so it doesn't interfere with stdout transcription output.
package enum Log {
    /// Set to true when --verbose is passed.
    nonisolated(unsafe) package static var verbose = false

    private static let logger = os.Logger(subsystem: "com.scribe.cli", category: "general")

    package static func debug(_ message: @autoclosure () -> String) {
        guard verbose else { return }
        let msg = message()
        logger.debug("\(msg, privacy: .public)")
        eprintln("[debug] \(msg)")
    }

    package static func info(_ message: @autoclosure () -> String) {
        guard verbose else { return }
        let msg = message()
        logger.info("\(msg, privacy: .public)")
        eprintln("[info] \(msg)")
    }

    package static func warning(_ message: @autoclosure () -> String) {
        let msg = message()
        logger.warning("\(msg, privacy: .public)")
        eprintln("[warn] \(msg)")
    }

    package static func error(_ message: @autoclosure () -> String) {
        let msg = message()
        logger.error("\(msg, privacy: .public)")
        eprintln("[error] \(msg)")
    }

    /// Print a user-facing status message to stderr (always shown, not just in verbose mode).
    package static func status(_ message: String) {
        eprintln(message)
    }

    /// Print a progress indicator to stderr (overwrites current line).
    package static func progress(_ message: String) {
        FileHandle.standardError.write(Data("\r\(message)".utf8))
    }
}

/// Print to stderr.
package func eprintln(_ message: String) {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
}
