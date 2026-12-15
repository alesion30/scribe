import Foundation
import Testing
@testable import ScribeKit

@Suite("Shell Command")
struct ShellCommandTests {

    @Test("末尾に足した引数は空白や引用符を含んでも 1 語として届く")
    func appendsOneWord() throws {
        let result = try ShellCommand.run("printf '%s|' ", appending: "/tmp/it's a dir", stdin: nil)
        #expect(result.succeeded)
        #expect(String(bytes: result.stdout, encoding: .utf8) == "/tmp/it's a dir|")
    }

    @Test("stdin を渡して stdout を受け取る")
    func pipesStdinToStdout() throws {
        let result = try ShellCommand.run("cat; :", appending: "ignored", stdin: Data("会議の内容\n".utf8))
        #expect(result.succeeded)
        #expect(String(bytes: result.stdout, encoding: .utf8) == "会議の内容\n")
    }

    @Test("終了ステータスを返す")
    func reportsStatus() throws {
        let result = try ShellCommand.run("exit 3; :", appending: "x", stdin: nil)
        #expect(result.status == 3)
        #expect(!result.succeeded)
    }

    @Test("stdin を読まずに終わるコマンドに大きな入力を渡しても落ちない")
    func survivesUnreadStdin() throws {
        let input = Data(repeating: UInt8(ascii: "a"), count: 1 << 20)
        let result = try ShellCommand.run("exit 1; :", appending: "x", stdin: input)
        #expect(result.status == 1)
    }

    @Test("stdin を読み終える前に大量に出力するコマンドでも詰まらない")
    func drainsStdoutWhileWriting() throws {
        let input = Data(repeating: UInt8(ascii: "a"), count: 1 << 20)
        let result = try ShellCommand.run("head -c 1048576 /dev/zero; cat >/dev/null; :", appending: "x", stdin: input)
        #expect(result.succeeded)
        #expect(result.stdout.count == 1 << 20)
    }

    @Test("待たずに起動したコマンドの stdout と stderr は、末尾に足した引数ごとログに残る")
    func launchWritesOutputToLog() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("scribe hook's \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appendingPathComponent("hook.log")

        let process = try ShellCommand.launch("echo out; echo err >&2; printf '%s' ", appending: dir.path, log: log)
        process.waitUntilExit()

        #expect(try String(contentsOf: log, encoding: .utf8) == "out\nerr\n\(dir.path)")
    }

    @Test("ログを作れないときは、コマンドを起動せずに失敗する")
    func launchFailsWithoutLog() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("scribe-none-\(UUID().uuidString)")
        #expect(throws: (any Error).self) {
            try ShellCommand.launch("true; :", appending: "x", log: missing.appendingPathComponent("hook.log"))
        }
    }

    @Test("POSIX でないログインシェルにも、包まずにコマンドを渡して stdin と stdout をつなぐ")
    func runsInNonPOSIXShell() throws {
        // zsh under another name stands in for fish: the name alone decides how the command is passed.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("scribe-shell-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fish = dir.appendingPathComponent("fish")
        try FileManager.default.createSymbolicLink(at: fish, withDestinationURL: URL(fileURLWithPath: "/bin/zsh"))

        let result = try ShellCommand.run("cat; printf '%s' ", appending: "it's", stdin: Data("会議\n".utf8), shellPath: fish.path)

        #expect(result.succeeded)
        // Only the end: on this path whatever the developer's own login files print comes first.
        #expect(String(bytes: result.stdout, encoding: .utf8)?.hasSuffix("会議\nit's") == true)
    }

    @Test("人に見せる 1 語は、必要なときだけクォートする")
    func quotesWordOnlyWhenNeeded() {
        #expect(ShellCommand.shellWord("2026-12-15_10-00-00") == "2026-12-15_10-00-00")
        #expect(ShellCommand.shellWord("/tmp/meetings/a.b") == "/tmp/meetings/a.b")
        #expect(ShellCommand.shellWord("週次 定例") == "'週次 定例'")
        #expect(ShellCommand.shellWord("it's") == "'it'\\''s'")
        #expect(ShellCommand.shellWord("") == "''")
    }

    // On a 3-core CI runner, three of these at once used to wait forever on stdin that was never written.
    @Test("同時に走るコマンドが並行実行用のスレッドを埋めても、stdin を受け取って終わる")
    func finishesWhileEveryThreadWaits() async throws {
        let count = ProcessInfo.processInfo.activeProcessorCount * 2
        try await withThrowingTaskGroup(of: CommandResult.self) { group in
            for _ in 0..<count {
                group.addTask { try ShellCommand.run("cat; :", appending: "x", stdin: Data("会議".utf8)) }
            }
            for try await result in group {
                #expect(String(bytes: result.stdout, encoding: .utf8) == "会議")
            }
        }
    }
}

@Suite("Notice")
struct NoticeTests {

    @Test("userInfo の JSON から同じ通知を復元できる")
    func roundTripsThroughUserInfo() throws {
        let notice = Notice(kind: .failed, title: "t", body: "b", url: nil, meetingId: "2026-12-15_09-00-00")
        #expect(Notice(userInfo: try notice.userInfo()) == notice)
    }
}
