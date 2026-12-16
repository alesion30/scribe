# scribe

マイクとシステム音声を録音し、[whisper.cpp](https://github.com/ggml-org/whisper.cpp) でローカルに文字起こしする macOS 向けのコマンドラインツール。処理はすべて端末内で完結し、データが外部に送られることはない。

## 機能

- **マイクとシステム音声の同時録音** — ScreenCaptureKit（macOS 15 以降）で両方を同時に取り込む
- **ローカル文字起こし** — whisper.cpp を Metal GPU アクセラレーション付きで端末内実行
- **逐次出力** — 文字起こしはデコードできたセグメントから順に書き出すので、長いファイルでも進捗が見え、途中で止めてもそこまでの結果が残る
- **確認付きの停止** — 録音は `q` を押して `y` で確定するまで止まらない。Ctrl+C はいつでも実行を中断し、録音と書き出し済みの転写を残す
- **柔軟なワークフロー** — 録音と文字起こしを一度に実行することも、個別に実行することもできる
- **録音の自動削除** — 文字起こしが済んだ録音は既定で削除する。残したいときは `--keep-audio` か `-w` を使う
- **時間範囲の文字起こし** — ファイルを切り出さずに、指定した区間だけを文字起こしできる
- **長時間録音への対応** — 長い音声を分割し、無音は VAD で飛ばすので、静かな区間で同じ行を繰り返さない
- **言語判定** — 自動判定、または ISO 639-1 コードでの明示指定
- **タイムスタンプ付き出力** — プレーンテキストのほか、セグメントごとの時刻を持つ SRT / WebVTT を出力できる
- **モデル管理** — whisper モデルのダウンロード・一覧・削除を CLI から実行
- **会議の後処理** — 録音した会議を文字起こしし、設定した外部コマンドで要約・保存してから、ローカルの録音を消す。失敗した工程からやり直せる
- **会議の自動録音** — メニューバーの常駐アプリが、カレンダーの予定に合わせて録音するかを尋ね、終わったら後処理に渡す

## 動作要件

- macOS 15.0 (Sequoia) 以降
- 画面収録の権限（システム設定 > プライバシーとセキュリティ > 画面収録とシステムオーディオ録音）
- 録音するコマンド（`scribe` と `scribe record`）は停止キーを標準入力から読むため、端末上で実行する必要がある

ソースからビルドする場合は、あわせて次が必要になる。

- Xcode 16 以降（ScreenCaptureKit などの SDK に必要）
- Swift 6.0 以降（`Package.swift` の `swift-tools-version: 6.0` が要求する下限）

このリポジトリでは、再現性のために `mise.toml` でビルド用の Swift ツールチェーンを 6.4.3 に固定している（`mise install` で導入される）。ビルド自体は Swift 6.0 以降であれば通るので、この固定は下限の引き上げではなく、開発環境をそろえるためのもの。

mise の Swift は、Xcode の SDK を使ってビルドする。SDK に入っている Swift のモジュール定義は、Xcode に同梱の Swift が書き出したものなので、それより古い Swift では読めずにビルドが失敗する（たとえば Xcode 27.3 の SDK は Swift 6.4.4 で書き出されていて、Swift 6.3 は `unknown argument: '-target-arch-variant'` で止まる）。Xcode を更新してこのエラーが出たら、`mise.toml` の Swift を Xcode の Swift（`xcrun swift --version`）に近い版へ上げ、`mise lock` でロックファイルを作り直す。

## インストール

### mise で導入する（推奨）

[mise](https://mise.jdx.dev/) が入っていれば、リリース版のバイナリを 1 コマンドで導入できる。mise 自体の導入方法は[公式のインストール手順](https://mise.jdx.dev/installing-mise.html)を参照。

```bash
mise use -g "github:Alesion30/scribe"
scribe --help
```

更新は `mise upgrade` で行う。

### ビルド済みバイナリを手動で展開する

[リリースページ](https://github.com/Alesion30/scribe/releases)から `scribe-macos-<arch>.tar.gz` をダウンロードする。tarball は `whisper.framework` を同梱した自己完結型なので、展開するだけで使える。

```bash
tar xzf scribe-macos-arm64.tar.gz
./scribe-macos-arm64/scribe --help
```

バイナリは自身の位置（`@loader_path`）を起点に `whisper.framework` を探すため、移動するときは同じディレクトリに置いたままにする。

### ソースからビルドする

ビルドに使う Swift ツールチェーンは `mise.toml` で固定してある。mise が未導入なら[公式のインストール手順](https://mise.jdx.dev/installing-mise.html)に従って入れる。

```bash
git clone https://github.com/Alesion30/scribe.git
cd scribe
mise install       # mise.toml に固定した Swift ツールチェーンを導入
mise run build     # swift build -c release
```

ビルドしたバイナリは `.build/release/scribe` に置かれる。動作確認と、`$PATH` の通ったディレクトリへの配置は次のとおり。

```bash
.build/release/scribe --help
cp .build/release/scribe /usr/local/bin/
```

ScreenCaptureKit などの Apple フレームワークの SDK は Xcode に含まれるものを使うため、mise とは別に Xcode 16 以降が必要になる。

利用できるタスクは `mise tasks` で一覧できる。

### モデルのダウンロード

scribe は whisper.cpp 互換のモデル（GGML 形式）を必要とする。設定されているモデルが標準モデル（[利用可能なモデル](#利用可能なモデル)を参照）で、まだダウンロードされていない場合、初回実行時に自動ダウンロードを提案するので、事前準備は必須ではない。

先にダウンロードしておく場合は次のようにする。

```bash
# 標準モデルは URL の指定が不要（既定: large-v3-turbo, 約 1.5 GB）
scribe model download large-v3-turbo

# 軽量な選択肢（約 141 MB、高速だが精度は落ちる）
scribe model download base

# 任意の URL から独自モデルを取得することもできる
scribe model download my-model -u https://example.com/ggml-my-model.bin
```

モデルは `~/.scribe/models/` に保存される。

## 使い方

### 録音して文字起こしする（既定動作）

```bash
# 録音し、q → y で止めた時点で文字起こしする
scribe

# モデルと言語を指定する
scribe -m base -l ja

# 録音を残す（既定では文字起こしが済んだ時点で削除される）
scribe --keep-audio

# 保存先を指定して録音を残す
scribe -w recording.wav

# 文字起こし結果を標準出力ではなくファイルに書き出す
scribe -o transcript.txt

# プレーンテキストではなく SRT 字幕として書き出す
scribe -f srt -o transcript.srt
```

録音は文字起こしのための中間ファイルなので、転写を書き終えた時点で削除する。残したいときは `--keep-audio` を付けるか、`-w` で保存先を指定する。

削除の対象は scribe が `~/.scribe/recordings/` に自動生成した WAV だけ。録音に失敗したとき、無音だったとき、文字起こしが失敗したとき、Ctrl+C で中断したときは削除せず、復旧や再実行に使える状態で残す。削除できなかった場合は、文字起こしが済んでいることと残っている WAV のパスをエラーとして表示する。

### 録音を止める

録音中に効くキーは 2 つ。

| キー | 動作 |
|---|---|
| `q` → `y` | 録音を終えて次に進む（既定動作なら文字起こし） |
| `Ctrl+C` | 実行そのものを終える |

`q` は確認を出すだけで、録音は止まらない。`y` を押すまで録音は続くので、押し間違えても `n` か `Esc` で元に戻れる。

```
Recording... Press q to stop, Ctrl+C to abort.
Stop recording? Press y to stop, n or Esc to keep recording.
Still recording... Press q to stop, Ctrl+C to abort.
```

Ctrl+C はどこで押しても実行を終える。録音中なら、そこまでの音声を WAV にまとめてパスを表示してから終了する。文字起こし中なら、そこまでに書き出した転写と、元の WAV を残して終了する。どちらも終了コードは 130。

```
Aborted. Recording kept at: ~/.scribe/recordings/2025-01-15_14-30-00.wav (14:30:00 → 14:52:10, 22m 10s)
```

停止キーは標準入力から読むので、`scribe` と `scribe record` は端末上で実行する必要がある。パイプやリダイレクトで標準入力が端末でない場合は、録音を始める前にその旨を表示して終了する。端末を持たない環境で使うなら、録音済みのファイルを渡す `scribe transcribe` を使う。

### 録音だけする

```bash
# 録音して WAV として保存する（文字起こしはしない）
scribe record -o meeting.wav

# システム音声のみ（マイクを使わない）
scribe record --no-mic

# マイクのみ（システム音声を取り込まない）
scribe record --no-system
```

`scribe record` は録音そのものが目的なので、WAV は削除しない。`scribe transcribe` も、指定された入力ファイルには手を付けない。

### 既存のファイルを文字起こしする

```bash
# WAV ファイルを文字起こしする
scribe transcribe recording.wav

# モデルと言語を指定する
scribe transcribe recording.wav -m large-v3-turbo -l ja

# ファイルの一部だけを文字起こしする（10:00 から 180 秒間）
scribe transcribe recording.wav --start 600 --duration 180

# 10:00 からファイルの終わりまで
scribe transcribe recording.wav --start 600

# プレーンテキストではなく WebVTT として書き出す
scribe transcribe recording.wav -f vtt

# 無音を飛ばさず、音声をそのまま whisper に渡す
scribe transcribe recording.wav --no-vad
```

### 長時間の録音

whisper は音声のスペクトログラムを、渡された範囲全体の最大フレームを基準に正規化し、そこから 80 dB 下を床に丸める。1 時間分を一度に渡すと大きな音がひとつあるだけで残りが床に沈み、デコーダはそれ以降ずっと同じ行を繰り返す。長い無音があるとデコードの手がかりがなくなり、さらに起きやすくなる。

scribe は既定でこの両方を避ける。

| オプション | 既定値 | 説明 |
|---|---|---|
| `--chunk-length <seconds>` | `600` | whisper 1 回あたりに渡す音声の長さ。正規化がこの範囲に閉じる。`0` にすると分割せず全体を渡す |
| `--vad` / `--no-vad` | 有効 | Silero VAD で無音を飛ばす。タイムスタンプは元の音声を指したまま変わらない |

VAD モデル（約 865 KB）は初回利用時に `~/.scribe/models/` へダウンロードされる。文字起こし用のモデルではないので `scribe model list` には出ない。

同じ行が連続した場合は最初の 1 件だけを残す。分割と VAD をすり抜けたループがあっても、残りの文字起こしが埋もれない。

### 出力形式

`--format` / `-f` で文字起こしの出力形式を選べる（既定: `txt`）。

| 形式 | 説明 |
|---|---|
| `txt` | セグメントごとに 1 行、タイムスタンプなし |
| `srt` | SubRip 字幕。通し番号と `HH:MM:SS,mmm` 形式の区間を持つ |
| `vtt` | WebVTT 字幕。`WEBVTT` ヘッダと `HH:MM:SS.mmm` 形式の区間を持つ |

タイムスタンプは音声の先頭からの経過時間。`--start` で一部だけを文字起こししたときも元ファイルの時刻のままなので、`--start 600` で作った字幕はそのまま元ファイルに重ねられる。

```
$ scribe transcribe meeting.wav -l ja -f srt
1
00:00:00,000 --> 00:00:03,320
次の会議は明日の午後3時から始まります。

2
00:00:03,320 --> 00:00:07,800
今日はとても良い天気ですね。
```

### 文字起こしの出力

セグメントは whisper がデコードした順に出力先へ追記されるので、長い録音でも処理中から結果を読める。

```bash
scribe transcribe meeting.wav -o transcript.txt
tail -f transcript.txt    # 別のシェルから
```

逐次書き出しの結果として、次の 2 点がある。

- 実行が失敗したり途中で中断したりしても、そこまでにデコードした分はファイルに残る
- 出力先はコマンド開始時に切り詰められる（シェルの `>` によるリダイレクトと同じ挙動）

文字起こしをファイルに出力する場合は、進捗率が標準エラー出力に表示される。既定の標準出力へ出す場合は、文字起こし結果自体が進捗になるため表示しない。

### 会議を自動で録音する（メニューバーのアプリ）

`Scribe.app` は、録音の取り忘れと止め忘れを防ぐための常駐アプリ。録音の開始と停止を通知で尋ね、録音を終えたら会議ディレクトリに書き出して `hook` のコマンドを呼ぶ。セットアップは[メニューバーのアプリを入れる](#メニューバーのアプリを入れる)を参照。

- 予定の開始時刻に「録音しますか？」と一度だけ通知する。［開始］を押したときだけ録音し、反応がなければ録音しない。終日の予定と、自分が辞退した予定には通知しない
- 予定にない打ち合わせは、メニューバーのアイコンから「予定なしで録音」で始める。進行中の予定があれば、その予定として録音することもできる
- 録音中は、予定の終了時刻を過ぎたときか、3 分間音がなかったときに「会議は終わりましたか？」と通知する。マイクの音は、直近 2 分のいちばん静かなレベルより十分に大きいときだけ数えるので、部屋の雑音は音に数えない。［停止して保存］で止まる。［続ける］を押すか反応がなければ、10 分後にもう一度尋ねる。自動では止めない
- 録音が 4 時間に達したら、ディスクを守るために止めて保存する
- 録音中に音声の取り込みが止まったら（画面収録の許可を取り消したときなど）、通知を出し、それまでの録音を保存する
- 録音を終えると、会議ディレクトリに `audio.wav` と `meta.json`（タイトル、日時、参加者）を書き出し、`hook` のコマンド（既定: `scribe process`）に会議ディレクトリのパスを付けて実行する。コマンドの出力は会議ディレクトリの `hook.log` に残る。アプリはコマンドの成否を見ない
- マイクとシステム音声のどちらにも音がなかった録音は、`audio.wav` を作らずフックも呼ばない。入力ごとの録音（`audio.mic.wav` など）は会議ディレクトリに残る
- `scribe process` と `scribe retry` の結果は、アプリが通知として出す。成功の通知を押すと保存先の URL を、失敗の通知を押すと会議ディレクトリを開く。アプリは起動時と 1 日 1 回、7 日以上残っている会議がないかも確かめる

アプリが起動していないとき、`scribe process` は `osascript` で通知を出す。この通知は「スクリプトエディタ」からの通知として表示され、押しても URL は開かない（URL は本文に入る）。

### 会議を要約して保存する

`scribe process` は、会議ディレクトリ（[会議ディレクトリ](#会議ディレクトリ)を参照）の録音を、文字起こし → 要約 → アップロード → 削除の順に進める。

```bash
scribe process ~/.scribe/meetings/2025-01-15_14-30-00
```

要約とアップロードは scribe 自身では行わず、設定ファイルの `summarize` と `upload` に書いたコマンドに任せる（[要約とアップロードのコマンド](#要約とアップロードのコマンド)を参照）。文字起こしの設定（`model`、`language`、`vad`、`chunkLength`、`format`）は、ほかのコマンドと同じく設定ファイルから読む。

各工程は結果をファイルとして残し、結果のファイルがすでにある工程は飛ばす。すべての工程が済むと、会議ディレクトリをまとめて削除し、保存先の URL を通知する。

途中の工程が失敗した場合は、終了コード 1 で終わり、会議ディレクトリをそのまま残す。通知には、やり直すためのコマンド `scribe retry <id>` が入る。`meetingsDir` の外の会議ディレクトリは `retry` で見つからないので、代わりに `scribe process <パス>` が入る。

#### 失敗した会議をやり直す

```bash
# 残っている会議と、次に実行する工程を一覧する
scribe retry

# 会議を、止まった工程から再開する
scribe retry 2025-01-15_14-30-00

# 要約コマンドを 1 つに絞って再開する（名前は summarize の name）
scribe retry 2025-01-15_14-30-00 --summarizer fallback
```

```
ID                   NEXT          AGE
2025-01-15_14-30-00  upload        2h 5m

Resume one with: scribe retry <id>
```

`--summarizer` が効くのは要約の工程だけ。`summary.md` がすでにある会議では警告を出して無視し、名前が正しいかも確かめない。別のコマンドで要約し直したいときは `summary.md` を消してから実行する。要約し直した会議に前の `url.txt` が残っていれば、それを消して新しい要約をアップロードし直す。

`<id>` は会議ディレクトリの名前で、`retry` は `meetingsDir` の下にある `<id>` を `scribe process` と同じ手順で処理する。失敗の原因（コマンドの終了コード、設定の不足など）は標準エラー出力に出るので、それを直してから実行し直す。済んだ工程はやり直さないので、アップロードだけが失敗した会議を再開しても、文字起こしと要約は繰り返さない。

`process` と `retry` は、実行のたびに `meetingsDir` を確認し、7 日以上残っている会議があれば通知する。

同じ会議ディレクトリに対して 2 つの実行が重ならないよう、`process` は会議ディレクトリの `.lock` をロックする。ほかの実行がロックを持っていれば、工程を進めずに終了する。

#### 会議ディレクトリ

会議ごとのディレクトリは `meetingsDir`（既定: `~/.scribe/meetings`）の下に、録音を開始した時刻（`yyyy-MM-dd_HH-mm-ss`）を名前として置く。この名前が会議の id になる。

```
~/.scribe/meetings/2025-01-15_14-30-00/
├── meta.json        # 会議の情報。会議ディレクトリであることの目印
├── audio.wav        # 録音
├── transcript.txt   # 文字起こし（拡張子は format に従う）
├── summary.md       # 要約コマンドの出力
└── url.txt          # アップロードコマンドが返した URL
```

`meta.json` は次の形をとる。`title` はない場合 `null` にする。日時は ISO 8601 で書く。

```json
{
  "title": "週次定例",
  "start": "2025-01-15T05:30:00Z",
  "end": "2025-01-15T06:00:00Z",
  "attendees": ["alice@example.com", "bob@example.com"]
}
```

手で録音した会議も、このディレクトリを作れば同じように処理できる。

```bash
id=2025-01-15_14-30-00
dir=~/.scribe/meetings/$id
mkdir -p "$dir"
scribe record -o "$dir/audio.wav"
cat > "$dir/meta.json" <<'JSON'
{ "title": "週次定例", "start": "2025-01-15T05:30:00Z", "end": "2025-01-15T06:00:00Z", "attendees": [] }
JSON
scribe process "$dir"
```

次に実行する工程は、どのファイルがあるかだけで決まる。

| 工程 | 結果のファイル |
|---|---|
| 文字起こし | `transcript.txt` / `transcript.srt` / `transcript.vtt` のいずれか |
| 要約 | `summary.md` |
| アップロード | `url.txt` |
| 削除 | （会議ディレクトリごと消す） |

結果はいったん `<ファイル名>.partial` に書き、完成してから本来の名前に置き換える。途中で落ちても残るのは `.partial` だけで、次の実行はそれを無視して書き直す。

削除するのは、`url.txt` があり、かつ `meta.json` がある会議ディレクトリだけ。`meta.json` のないディレクトリは、`process` が最初の工程に入る前に断る。

#### 要約とアップロードのコマンド

どちらも設定ファイルにシェルのコマンドラインとして書く。scribe は利用者のログインシェルを `-l -c` 付きで起動してこれを実行するので、`PATH` が最小限の環境から呼ばれても、シェルの設定で通したコマンドが見つかる。会議ディレクトリのパスは、シェル向けにクォートして最後の引数として付け足す。コマンドの標準エラー出力は、そのまま scribe の標準エラー出力に流れる。ログインシェルが sh・bash・zsh・dash・ksh のどれかなら、シェルの設定ファイル（`.zprofile` など）が標準出力に書いたものは結果に混ぜず、標準エラー出力に流す。fish などそれ以外のシェルでは、標準入力と標準出力をシェルごとつなぐので、設定ファイルが標準出力に書いたものも結果に入り、設定ファイルの中で標準入力を読むコマンド（`-n` なしの `ssh` など）は要約コマンドへの入力を先に読んでしまう。ログインシェルは `-l` と `-c` を一緒に受け付ける必要があるので、csh と tcsh では動かない。

要約コマンドは、標準入力から次の Markdown を受け取り、要約を Markdown で標準出力に書く。

````
<prompt.md の内容>

## meta.json

```json
<meta.json の内容>
```

## transcript

<文字起こしの内容>
````

終了コードが 0 で、標準出力が空白だけでなければ成功とみなし、`summary.md` に保存する。それ以外は失敗として標準エラー出力にコマンドの名前を出し、`summarize` の次のコマンドで再試行する。すべて失敗したら、要約の工程が失敗する。

プロンプトは `~/.scribe/prompt.md` の 1 ファイルだけで、テンプレートの仕組みはない。ファイルがなければ、`scribe process` が初回に既定の日本語のプロンプトを書き出すので、それを直接編集する。

アップロードコマンドは標準入力を受け取らない。会議ディレクトリの中のファイルを好きな場所に保存し、保存先の URL を標準出力の最後の行に書く。終了コードが 0 で、空行を除いた最後の行がスキームを持つ絶対 URL であれば成功とみなし、`url.txt` に保存する。終了コードが 0 でも最後の行が URL でなければ失敗として扱い、会議ディレクトリは消さない。

### モデルを管理する

```bash
# ダウンロード済みのモデルを一覧する
scribe model list

# 標準モデルを名前だけでダウンロードする
scribe model download <name>

# 任意の URL から独自モデルをダウンロードする
scribe model download <name> -u <url>

# モデルを削除する
scribe model remove <name>
```

### 詳細ログを出す

どのコマンドにも `-v` / `--verbose` を付けると、標準エラー出力に詳細なログが出る。whisper.cpp 自身のログ（モデル読み込み・VAD・Metal など）も、このときだけ表示する。

```bash
scribe -v -m base
```

## 設定

scribe の設定は階層的に解決される。優先度は高い順に次のとおり。

1. CLI のフラグ
2. 設定ファイル（`~/.scribe/config.json`）
3. 組み込みの既定値

### 設定ファイル

`~/.scribe/config.json` を作ると、既定値を永続化できる。

```json
{
  "model": "large-v3-turbo",
  "language": "auto",
  "format": "txt",
  "recordingDir": "~/.scribe/recordings",
  "vad": true,
  "chunkLength": 600,
  "noMic": false,
  "noSystem": false,
  "meetingsDir": "~/.scribe/meetings",
  "summarize": [
    { "name": "primary", "command": "my-summarizer --flag" },
    { "name": "fallback", "command": "other-summarizer" }
  ],
  "upload": "my-uploader"
}
```

会議の後処理（[会議を要約して保存する](#会議を要約して保存する)を参照）には、次の項目を使う。

| 項目 | 既定値 | 説明 |
|---|---|---|
| `meetingsDir` | `~/.scribe/meetings` | 会議ディレクトリを置く場所 |
| `hook` | `scribe process` | 会議の録音を終えたあとに、会議ディレクトリのパスを付けて実行するコマンド。scribe の CLI 自身はこの項目を読まない |
| `summarize` | なし | 要約コマンドの一覧。`name` と `command` を持つ要素を、試す順に並べる |
| `upload` | なし | アップロードコマンド |

`summarize` と `upload` に既定値はない。設定していなければ、その工程は設定の項目名を示して失敗し、会議ディレクトリは残る。

すべての項目は任意。JSON Schema を [`schema/config.schema.json`](schema/config.schema.json) に用意してある。

### 環境変数

| 変数 | 説明 |
|---|---|
| `SCRIBE_HOME` | ベースディレクトリを上書きする（既定: `~/.scribe`） |

### ディレクトリ構成

```
~/.scribe/
├── config.json        # 設定ファイル（任意）
├── prompt.md          # 要約コマンドに渡すプロンプト（scribe process が初回に書き出す）
├── meetings/          # 処理待ちの会議ディレクトリ
│   └── 2025-01-15_14-30-00/
├── models/            # ダウンロードした whisper モデル
│   ├── base.bin
│   └── silero-v5.1.2.bin   # VAD モデル（初回利用時に取得）
└── recordings/        # 保存した録音データ
    └── 2025-01-15_14-30-00.wav
```

録音ファイル名には録音を開始した時刻が入る。長時間の録音でも、ファイル名からどのセッションかを判別できる。録音を残した場合は、保存先と録音の全体の範囲を表示する。

```
Recording saved to: ~/.scribe/recordings/2025-01-15_14-30-00.wav (14:30:00 → 16:37:48, 2h 7m 48s)
```

既定動作で文字起こしまで済ませた場合、この WAV は削除され、範囲だけを表示する。

```
Recording deleted after transcription (14:30:00 → 16:37:48, 2h 7m 48s)
```

### クラッシュリカバリ

録音中の音声は、入力ソースごとに 1 ファイルずつディスクへ書き出している。

```
recordings/
├── 2025-01-15_14-30-00.mic.wav
└── 2025-01-15_14-30-00.system.wav
```

録音を停止すると、これらは `2025-01-15_14-30-00.wav` にミックスされて削除される。scribe が強制終了したりマシンの電源が落ちたりした場合は、直前の 1 秒までを収めた再生可能な WAV としてそのまま残るので、次のように直接文字起こしできる。

```bash
scribe transcribe ~/.scribe/recordings/2025-01-15_14-30-00.mic.wav
```

ミックス後の WAV も、既定動作で文字起こしが済めば削除される。文字起こしを終える前に落ちた場合は残るので、そこから再開できる。

### メニューバーのアプリを入れる

アプリは配布せず、手元でビルドして入れる。macOS はマイクや画面収録の許可をアプリの署名に結び付けるので、再ビルドしても許可が消えないよう、固定の自己署名証明書で署名する。

1. 署名用の証明書をログインキーチェーンに作る。最初の 1 回だけでよい。途中でログインパスワードを尋ねられる

   ```bash
   ./scripts/create-signing-identity.sh
   ```

   証明書の名前は `Scribe Local Signing`。別の名前の証明書を使うときは `SCRIBE_CODESIGN_IDENTITY` に名前を入れる。証明書がなければアドホック署名でビルドするが、その場合は再ビルドのたびに許可を求められる。

2. アプリをビルドし、`~/Applications` に入れて起動する

   ```bash
   mise run app
   ditto .build/Scribe.app ~/Applications/Scribe.app
   open ~/Applications/Scribe.app
   ```

3. 通知、カレンダー、マイク、画面収録の許可を求められるので、すべて許可する。録音を始められなかったときの通知に、設定場所が出る。許可しても録音を始められないときは、アプリを再起動する
4. システム設定 > 通知 > Scribe で、通知のスタイルを「通知パネル」にする。既定の「バナー」では、［開始］などのボタンが数秒で消える
5. メニューバーのアイコンから「ログイン時に起動」を選ぶ。ログイン項目に登録され、ログインのたびにアプリが起動する
6. 設定ファイルの `hook` で、録音を終えたあとに実行するコマンドを指定する。既定は `scribe process`。コマンドはログインシェル（`-l -c`）で実行するので、シェルの設定で `PATH` が通っていれば絶対パスでなくてよい

更新するときは、手順 2 をもう一度実行する。同じ証明書で署名する限り、許可は引き継がれる。

シェルの設定で指定した `SCRIBE_HOME` は、アプリには届かない。ログイン時や Finder から起動したアプリはシェルの環境変数を受け取らないので、アプリは `~/.scribe` を使う。

## 権限

初回実行時に、macOS が次の権限を求める。

| 権限 | 用途 | 設定場所 |
|---|---|---|
| 画面収録とシステムオーディオ録音 | システム音声の取り込み | システム設定 > プライバシーとセキュリティ > 画面収録とシステムオーディオ録音 |
| マイク | マイク入力の取り込み | システム設定 > プライバシーとセキュリティ > マイク |

CLI の権限は、scribe を起動したターミナルアプリ（Terminal、iTerm2 など）に対して許可する。メニューバーのアプリは、これに加えて通知とカレンダーの許可を求める。アプリの権限は、ターミナルではなく Scribe に対して許可する。

画面収録の権限がないと、ScreenCaptureKit はエラーを返さず応答しなくなる。scribe は 10 秒待って応答がなければ設定場所を示して終了するので、録音中に見えたまま何も録れていない状態にはならない。システム音声が不要なら `--no-system` で回避できる。

## 利用可能なモデル

| モデル | サイズ | 特徴 |
|---|---|---|
| `tiny` | 約 74 MB | 最速だが精度は最も低い |
| `base` | 約 141 MB | 動作確認向け |
| `small` | 約 465 MB | 速度と精度のバランス型 |
| `medium` | 約 1.4 GB | 精度重視 |
| `large-v3-turbo` | 約 1.5 GB | 速度と精度のバランスが最も良い（既定） |
| `large-v3` | 約 2.9 GB | 最も精度が高い |

これらの標準モデルは名前だけでダウンロードできる（`scribe model download <name>`）。実体は [Hugging Face](https://huggingface.co/ggerganov/whisper.cpp/tree/main) で `ggml-*.bin` として公開されているもの。

無音の読み飛ばしにはこれとは別に `silero-v5.1.2`（約 865 KB、[ggml-org/whisper-vad](https://huggingface.co/ggml-org/whisper-vad) 提供）を使う。`--no-vad` を付けない限り自動で取得される。

## 開発

### テスト

ユニットテストと結合テストは `Tests/` にある。録音まわり（`ScribeKit`）のテストは `Tests/ScribeKitTests/`、CLI と文字起こしのテストは `Tests/scribeTests/` に置く。

```bash
mise run test    # swift test
```

結合テスト（`TranscriptionIntegrationTests`）は日本語の WAV フィクスチャを実際の `WhisperContext` に通し、文字起こしパイプラインのリグレッションを検出する。設定されている whisper モデルがローカルにない場合は自動的にスキップされるので、クローン直後でもテストは失敗しない。

結合テストで使うモデルを変えるには次のようにする。

```bash
SCRIBE_TEST_MODEL=base mise run test
```

### Lint

SwiftLint の設定は `.swiftlint.yml` にある。現状は違反ゼロなので、何か報告されたらそれは変更が持ち込んだもの。

```bash
mise run lint                  # swiftlint lint --strict。警告も失敗扱いになる
mise exec -- swiftlint --fix   # 自動修正できるルールを適用する
```

長さと命名のしきい値は既定より緩めてある。信号処理のコードでは短いループ添字や長めの関数のほうが読みやすく、既定に合わせるとコードのほうが歪むため。

### CI

`.github/workflows/quality.yml` が、PR と `main` への push のたびに動く。Swift のビルドとテストは GitHub ホストの `macos-15` runner、PR タイトルの検証は `ubuntu-latest` で走る。

| ジョブ | 実行内容 |
|---|---|
| Conventional PR title | PR タイトルが Conventional Commits に沿っているかを検証する |
| Swift build and test | `swift build -c debug` のあと `mise run test`（どちらも mise の Swift 6.4.3） |
| SwiftLint | `mise run lint` |

squash merge のコミット subject は PR タイトルから作られ、それがリリースの採番に使われる。そのためタイトルを編集したときも検証し直す。逆にタイトルや本文だけの編集では Swift のジョブは走らせない。

ツールチェーンは runner 同梱の Xcode ではなく `mise.toml` のものを使う。`mise.lock` が checksum まで固定しているので、手元と CI が同じ Swift・同じ SwiftLint でビルドされる。`release.yml` も同じ mise の toolchain を使うので、PR が緑なのにリリースだけ落ちることはない。

runner には whisper モデルがないので `TranscriptionIntegrationTests` はスキップされ、CI ではユニットテストだけが走る。実際の文字起こしはローカルでの確認に任せる。下記のスモークテストを実行するか、`SCRIBE_TEST_MODEL` を指定して手元のモデルで結合テストを回す。

### リリース

`main` で `.github/workflows/release.yml` を `workflow_dispatch` から実行すると、バージョンの採番から Release の公開までが一度に走る。

次のバージョンは、前回のリリースタグ以降に `main` へ入ったコミットの subject から決まる。

| コミット | 上げ幅 |
|---|---|
| `feat:` | minor |
| `fix:` / `perf:` | patch |
| `!` 付き、または本文に `BREAKING CHANGE:` | major |

`docs:` や `chore:` しかない場合は、Release を作らずに理由を出して失敗する。手元で次のバージョンを確認するには `./scripts/next-version.sh` を実行する。

採番したバージョンは `Sources/scribe/Scribe.swift` に書き戻され、`chore(release): vX.Y.Z` として `main` にコミットされる。タグと Release はこのコミットを指すので、バージョン文字列を手で書き換える必要はない。

公開済みのタグと Release は書き換えない。同じタグが既にあればビルドを始める前に止まる。

コミットは GitHub App のトークンで作る。`main` の ruleset を bypass するためで、`RELEASE_APP_ID` と `RELEASE_APP_PRIVATE_KEY` の 2 つの Secret を必要とする。

### スモークテスト

リリースビルドを作り、既知のフィクスチャが期待どおり文字起こしされるかを確認する一発実行のスクリプト。

```bash
mise run smoke                                        # 既定: 天気サンプルで「天気」を探す
./scripts/smoke.sh -f path/to.wav -k expected_word    # フィクスチャと期待キーワードを変更する
./scripts/smoke.sh -h                                 # ヘルプ
```

### フィクスチャの再生成

フィクスチャは `Tests/scribeTests/Fixtures/` にコミットしてある。`ScribeKitTests` も同じファイルをこの場所から直接読む。macOS の `say`（Kyoko の音声）で再生成するには次を実行する。

```bash
./scripts/generate-fixtures.sh
```

scribe の文字起こしパイプラインが扱う形式に合わせて、16 kHz モノラル 16 bit の WAV を書き出す。再生成した結果は macOS のバージョンによって多少バイト列が変わることがある。

## アーキテクチャ

scribe は次の技術で構成している。

- **[ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit)** — `captureMicrophone` に対応した macOS の音声・画面キャプチャフレームワーク（macOS 15 以降）
- **[whisper.cpp](https://github.com/ggml-org/whisper.cpp)** — OpenAI Whisper の C/C++ 実装。XCFramework として組み込み、Metal GPU アクセラレーションを利用する
- **[Swift Argument Parser](https://github.com/apple/swift-argument-parser)** — 型安全な CLI 引数のパース
- **[Accelerate (vDSP)](https://developer.apple.com/documentation/accelerate/vdsp)** — ハードウェアアクセラレーションによる音声信号処理

録音（キャプチャ、ミックス、WAV の読み書き）と、設定・会議ディレクトリ・外部コマンドの実行・通知は、whisper に依存しない `ScribeKit` ライブラリ（`Sources/ScribeKit/`）にまとめてある。CLI（`Sources/scribe/`）はその上に文字起こしとサブコマンドを載せている。

メニューバーのアプリ（`Sources/ScribeApp/`）も `ScribeKit` だけに依存するので、whisper.framework を同梱しない。録音を始めるか・止めるかの判断は、時刻を外から渡す状態機械 `MeetingCoordinator`（`ScribeKit`）にまとめてあり、アプリは予定・時刻・無音の長さを渡して、返ってきた通知や録音の操作を実行するだけになっている。

## ライセンス

MIT

## 謝辞

- [OpenAI Whisper](https://github.com/openai/whisper) — 原典となる音声認識モデル
- [whisper.cpp](https://github.com/ggml-org/whisper.cpp) — 高性能な C/C++ 推論エンジン
