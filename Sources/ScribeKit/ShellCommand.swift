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
    /// `shellPath` is the shell to run it in, the user's login shell unless a test picks another.
    package static func run(
        _ command: String,
        appending argument: String,
        stdin input: Data?,
        shellPath: String = loginShell
    ) throws -> CommandResult {
        // Files, not pipes: a pipe needs another thread to feed it while this one waits, and when every
        // thread is waiting in here, as with several commands on a small machine, none is left to do it.
        let files = FileManager.default.temporaryDirectory.appendingPathComponent("scribe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: files) }

        let stdoutFile = files.appendingPathComponent("stdout")
        try Data().write(to: stdoutFile)
        // Never the terminal: a command that waits on stdin would hang a run nobody is watching.
        var stdinPath = "/dev/null"
        if let input {
            let stdinFile = files.appendingPathComponent("stdin")
            try input.write(to: stdinFile)
            stdinPath = stdinFile.path
        }

        let commandLine = "\(command) \(shellQuoted(argument))"
        let process: Process
        if posixShells.contains(URL(fileURLWithPath: shellPath).lastPathComponent) {
            // The files are wired to the command alone, so what the shell's login and logout files print
            // goes to stderr instead of into a summary or after an upload's URL. The newline before the
            // brace keeps a trailing comment in the command from swallowing it.
            process = shell("{ \(commandLine)\n} <\(shellQuoted(stdinPath)) >\(shellQuoted(stdoutFile.path))", path: shellPath)
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.standardError
        } else {
            // fish before 4.1 has no { } group to wrap the command in, so the files go to the shell
            // itself, and anything its login files print lands in the result as well.
            process = shell(commandLine, path: shellPath)
            process.standardInput = try FileHandle(forReadingFrom: URL(fileURLWithPath: stdinPath))
            process.standardOutput = try FileHandle(forWritingTo: stdoutFile)
        }

        process.standardError = FileHandle.standardError

        try process.run()
        process.waitUntilExit()

        return CommandResult(status: process.terminationStatus, stdout: try Data(contentsOf: stdoutFile))
    }

    /// Login shells that parse the POSIX `{ }` group and redirections `run` wraps a command in.
    private static let posixShells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh"]

    /// Start `command` with `argument` appended and return without waiting for it to exit.
    ///
    /// stdout and stderr go to `log`, the only place its outcome shows up: the caller does not follow the run.
    @discardableResult
    package static func launch(_ command: String, appending argument: String, log: URL) throws -> Process {
        let process = shell("\(command) \(shellQuoted(argument))")
        guard FileManager.default.createFile(atPath: log.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: log.path])
        }
        let output = try FileHandle(forWritingTo: log)
        // The child keeps its own copy of the descriptor, so ours can go as soon as it has started.
        defer { try? output.close() }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output

        try process.run()
        return process
    }

    private static func shell(_ script: String, path: String = loginShell) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        // A login shell, because a launchd-started hook gets a PATH that cannot find user-installed tools.
        process.arguments = ["-l", "-c", script]
        return process
    }

    /// Quote `value` as one word for a POSIX shell.
    package static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// `value` as one word for a POSIX shell, quoted only when it has to be, so a command shown to the
    /// user stays readable.
    package static func shellWord(_ value: String) -> String {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_@%+=:,./-")
        return !value.isEmpty && value.unicodeScalars.allSatisfy(plain.contains) ? value : shellQuoted(value)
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
