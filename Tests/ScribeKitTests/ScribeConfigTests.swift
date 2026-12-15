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
              "summarize": [
                { "name": "primary", "command": "my-summarizer --fast" },
                { "name": "fallback", "command": "other-summarizer" }
              ],
              "upload": "my-uploader"
            }
            """
        let config = try JSONDecoder().decode(ScribeConfig.self, from: Data(json.utf8))

        #expect(config.resolvedFormat == .srt)
        #expect(config.resolvedMeetingsDir == (NSHomeDirectory() as NSString).appendingPathComponent("meetings"))
        #expect(config.resolvedHook == "scribe process --verbose")
        #expect(config.summarize == [
            SummarizeCommand(name: "primary", command: "my-summarizer --fast"),
            SummarizeCommand(name: "fallback", command: "other-summarizer")
        ])
        #expect(config.upload == "my-uploader")
    }

    @Test("会議まわりのキーがない既存の設定も読み込め、既定値になる")
    func defaultsWithoutMeetingKeys() throws {
        let config = try JSONDecoder().decode(ScribeConfig.self, from: Data(#"{ "model": "base" }"#.utf8))

        #expect(config.resolvedModel == "base")
        #expect(config.resolvedHook == "scribe process")
        #expect(config.resolvedMeetingsDir.hasSuffix("/meetings"))
        #expect(config.summarize == nil)
        #expect(config.upload == nil)
    }

    @Test("summarize の要素に command がなければ読み込みに失敗する")
    func rejectsIncompleteSummarizer() {
        let json = #"{ "summarize": [ { "name": "primary" } ] }"#
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(ScribeConfig.self, from: Data(json.utf8))
        }
    }
}
