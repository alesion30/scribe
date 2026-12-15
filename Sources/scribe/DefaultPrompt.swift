import Foundation
import ScribeKit

/// The prompt `process` writes to `<SCRIBE_HOME>/prompt.md` when the user has none, for them to edit in place.
enum DefaultPrompt {
    static let text = """
        あなたは会議の議事録をまとめる担当者だ。このあとに、会議のメタデータ（meta.json）と文字起こしを渡す。
        これをもとに、日本語の Markdown で議事録を書いてほしい。

        出力するのは議事録の本文だけにする。前置きや、出力についての説明は書かない。

        ## 議事録の構成

        次の見出しの順に書く。該当する内容がない見出しは「なし」とだけ書く。

        - `# タイトル`: meta.json の title を使う。title が null なら、会議の内容から短く付ける
        - 日時と参加者: meta.json の start と end、attendees から書く。attendees が空なら参加者は省く
        - `## 要約`: 会議の目的と結論を 3〜5 文でまとめる
        - `## 決定事項`: 決まったことを箇条書きにする
        - `## アクションアイテム`: `- [ ] 担当者: 内容（期限）` の形で書く。担当者が分からなければ「未定」とする
        - `## 議論の内容`: 話題ごとに小見出しを立て、主な意見と結論に至った経緯をまとめる
        - `## 未解決の論点`: 持ち越しになった論点や、確認が必要な事項を書く

        ## 書き方

        - 文字起こしは音声認識の結果なので、誤変換や話者の取り違えを含む。文脈から明らかな誤りは直し、判断できない固有名詞は文字起こしのまま残す
        - 文字起こしにないことを推測で補わない
        - 雑談や、本題と関係のないやり取りは省く
        """

    /// Write the default prompt to `path` unless a prompt is already there.
    static func install(at path: String) throws {
        guard !FileManager.default.fileExists(atPath: path) else { return }
        try Data((text + "\n").utf8).write(to: URL(fileURLWithPath: path))
        Log.status("Wrote the default summarize prompt to \(path). Edit it to change the summary.")
    }
}
