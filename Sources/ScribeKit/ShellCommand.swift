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

        let (stdoutPipe, stdinPipe) = try spawnLock.withLock {
            let stdoutPipe = Pipe()
            let stdinPipe = input.map { _ in Pipe() }
            closeOnExec([stdoutPipe, stdinPipe].compactMap(\.self))
            process.standardOutput = stdoutPipe
            // Never the terminal: a command that waits on stdin would hang a run nobody is watching.
            process.standardInput = stdinPipe ?? FileHandle.nullDevice
            try process.run()
            return (stdoutPipe, stdinPipe)
        }

        let writer = DispatchGroup()
        if let input, let stdinPipe {
            let handle = stdinPipe.fileHandleForWriting
            // A command that exits without reading its input must fail on its own status, not kill us with SIGPIPE.
            _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
            DispatchQueue.global().async(group: writer) {
                try? handle.write(contentsOf: input)
                try? handle.close()
            }
        }

        // Read while the input is still being written, or a command that answers early fills its pipe and deadlocks.
        let output = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        writer.wait()

        return CommandResult(status: process.terminationStatus, stdout: output)
    }

    /// Held from creating a command's pipes until it has started, so no other command spawned
    /// meanwhile can inherit them.
    private static let spawnLock = NSLock()

    /// Keep pipes out of every child but the one they are handed to.
    ///
    /// Foundation creates pipes that any child spawned meanwhile inherits. When two commands run at
    /// once, each then holds the other's stdin open, neither sees EOF, and both wait forever. The
    /// intended child still gets its ends: they are duplicated onto 0 and 1, which clears the flag.
    private static func closeOnExec(_ pipes: [Pipe]) {
        for pipe in pipes {
            for handle in [pipe.fileHandleForReading, pipe.fileHandleForWriting] {
                _ = fcntl(handle.fileDescriptor, F_SETFD, FD_CLOEXEC)
            }
        }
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
