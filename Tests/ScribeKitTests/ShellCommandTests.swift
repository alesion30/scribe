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
