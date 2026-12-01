# CLAUDE.md

## 概要

- [Kugutsu](https://github.com/myuron/kugutsu)のplugin
- Claude CodeをGUIで扱うためのタブを追加する。イメージはClaude CodeのVSCode拡張機能
- 現在のKugutsuで作れるタブはTerminalのみ。そこにClaude Codeタブを並べられるようにする

## UIイメージ

デザインモック: https://claude.ai/artifact/8g6EyVie9eBs43vevw2CFH

### 全体

- Kugutsu本体の構成（ワークスペースバー、タブバー、Agentサイドバー、ステータスライン）はそのまま使う
- 配色はKugutsuのテーマに従う。無彩色を基調にし、色はAgentの状態（working / blocked / done）にだけ使う
  - 例外として、Claude Codeタブのアイコンだけはクレイ色（`#d97757`）にする
- Claude Codeタブは、Terminalタブと同じタブバーに並ぶ1つのタブとして開く

### Claude Codeタブ

- セッションヘッダー: セッション名、作業ディレクトリとブランチ、contextの使用率、セッション履歴、「TUIで開く」ボタン（同じセッションを従来のターミナル表示に切り替える）
- 会話の表示
  - ユーザーのメッセージ（添付したファイルや行範囲をチップで表示）
  - アシスタントのテキスト
  - ツール呼び出しは1行ずつ畳んで表示する（例: `Read src/sidebar_view.rs · 312 lines`）
  - TODOリスト
  - Editは差分カードで表示する（追加・削除の行数と「エディタで開く」）
  - 実行中の表示（ツール名、コマンド、経過時間、「Escで中断」）
- 入力欄
  - 添付したコンテキストのチップ（ファイル、ペインの出力など）
  - `@` でファイル、`/` でコマンド
  - ファイル添付、権限モードの切り替え（例: 編集前に確認）、モデルの切り替え
  - Enterで送信、Shift+Enterで改行。実行中は送信ボタンが中断ボタンになる

### 許可リクエスト（blocked）

- 会話の中にカードとして出す。内容は実行するコマンドとその説明
- 選択肢は「許可」「このセッション中は常に許可」「拒否して指示を伝える」。番号キー1〜3でも選べる
- 返答を待つ間は入力欄を無効にする。タブの下線とステータスラインはblocked色にする

### Kugutsu本体との連携

- Agentサイドバーには、GUIのClaude CodeもTUIのAgentと同じ形で並べる（状態アイコン、タブ名、`GUI` / `TUI` の区別）
- サイドバー下部に、作業ディレクトリの過去のセッションを表示する
- ステータスラインの位置表示は `Workspace 1 › 2: Claude Code › session <id>` の形にする

### タブの開き方

- 新規タブの選択肢: Terminal / Claude Code（新規セッション） / Claude Code（セッションを再開）
- pluginはキーを割り当てない。利用者が `init.lua` で割り当てる

```lua
kugutsu.plugins.setup({ "myuron/claude-code.kugutsu" })
kugutsu.keymap.set("<prefix>a", function()
  require("claude-code").new_tab()
end, { desc = "New Claude Code tab" })
```

### 未決定

- タブとして開くだけでよいか、ペインとしてTerminalの隣にも置けるようにするか
- GUIとTUIを同じセッションで切り替える機能（「TUIで開く」）を入れるか
- 差分を会話の中だけで見せるか、別の欄を設けるか

## 構成

- Kugutsu本体がチャットビューを描き、このpluginは内容を流し込む（myuron/kugutsu#74 の方針B）
- `claude -p --input-format stream-json --output-format stream-json --permission-prompt-tool stdio` を `kugutsu.process` で常駐させる
  - 許可の確認（`can_use_tool`）、`initialize`、`interrupt`、`set_permission_mode`、`set_model` はAgent SDKと同じ制御メッセージで、Claude Codeの公開ドキュメントにはない。CLIの更新で変わり得る
  - `system:init` は最初の発言を送るまで来ない。`/` の候補とモデルの一覧は `initialize` の応答から作る
- `lua/claude-code/`
  - `protocol.lua`: Claude Codeとやりとりするメッセージ
  - `transcript.lua`: ツール呼び出しなどをチャットビューの項目に変換する（`kugutsu` を呼ばない）
  - `session.lua`: 1つのタブのプロセスとビューをつなぐ
  - `init.lua`: 設定と `new_tab` / `continue` / `resume`

## 技術スタック

- 開発環境: Nix
- テスト: `lua tests/run.lua`（偽の `kugutsu` を使う。偽のAPIはKugutsuのREADMEと同じ検査をする）
- 整形: stylua（`nix fmt`）

## コミット規約

- Conventional Commitsに準拠する
- Commit messageは英語で記載する
