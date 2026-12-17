import Foundation
import Testing
@testable import ScribeKit

@Suite("Scribe Config")
struct ScribeConfigTests {

    @Test("会議まわりの設定キーを読み込む")
    func decodesMeetingKeys() throws {
        let json = """
            {
              "format": "srt",
              "meetingsDir": "~/meetings",
              "hook": "scribe process --verbose",
              "after": [
                { "name": "summarize", "command": "my-summarizer --fast" },
                { "name": "save", "command": "my-uploader" }
              ]
            }
            """
        let config = try JSONDecoder().decode(ScribeConfig.self, from: Data(json.utf8))

        #expect(config.resolvedFormat == .srt)
        #expect(config.resolvedMeetingsDir == (NSHomeDirectory() as NSString).appendingPathComponent("meetings"))
        #expect(config.resolvedHook == "scribe process --verbose")
        #expect(config.after == [
            AfterCommand(name: "summarize", command: "my-summarizer --fast"),
            AfterCommand(name: "save", command: "my-uploader")
        ])
    }

    @Test("会議まわりのキーがない既存の設定も読み込め、既定値になる")
    func defaultsWithoutMeetingKeys() throws {
        let config = try JSONDecoder().decode(ScribeConfig.self, from: Data(#"{ "model": "base" }"#.utf8))

        #expect(config.resolvedModel == "base")
        #expect(config.resolvedHook == "scribe process")
        #expect(config.resolvedMeetingsDir.hasSuffix("/meetings"))
        #expect(config.after == nil)
    }

    @Test("after の要素に command がなければ読み込みに失敗する")
    func rejectsIncompleteAfterCommand() {
        let json = #"{ "after": [ { "name": "summarize" } ] }"#
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(ScribeConfig.self, from: Data(json.utf8))
        }
    }
}
