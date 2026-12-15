import Foundation

/// How a user-configured command ended.
package struct CommandResult: Equatable, Sendable {
    package let status: Int32
    package let stdout: Data

    package var succeeded: Bool { status == 0 }
}

/// Runs a command string from the config through the user's login shell.
package enum ShellCommand {
    /// Run `command` with `argument` appended as its last word, feeding `stdin` and collecting stdout.
    ///
    /// stderr goes straight to ours, so whatever the command reports reaches the user unchanged.
    package static func run(_ command: String, appending argument: String, stdin input: Data?) throws -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: loginShell)
        // A login shell, because a launchd-started hook gets a PATH that cannot find user-installed tools.
        process.arguments = ["-l", "-c", "\(command) \(shellQuoted(argument))"]
        process.standardError = FileHandle.standardError

        // Files, not pipes: a pipe needs another thread to feed it while this one waits, and when every
        // thread is waiting in here, as with several commands on a small machine, none is left to do it.
        let files = FileManager.default.temporaryDirectory.appendingPathComponent("scribe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: files) }

        let stdoutFile = files.appendingPathComponent("stdout")
        try Data().write(to: stdoutFile)
        process.standardOutput = try FileHandle(forWritingTo: stdoutFile)

        if let input {
            let stdinFile = files.appendingPathComponent("stdin")
            try input.write(to: stdinFile)
            process.standardInput = try FileHandle(forReadingFrom: stdinFile)
        } else {
            // Never the terminal: a command that waits on stdin would hang a run nobody is watching.
            process.standardInput = FileHandle.nullDevice
        }

        try process.run()
        process.waitUntilExit()

        return CommandResult(status: process.terminationStatus, stdout: try Data(contentsOf: stdoutFile))
    }

    /// Quote `value` as one word for a POSIX shell.
    package static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The user's shell from the password database, which holds even when SHELL is unset.
    static var loginShell: String {
        if let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell {
            let path = String(cString: shell)
            if !path.isEmpty { return path }
        }
        return "/bin/zsh"
    }
}
