# ASSISTANTS.md 仕様: 自己確認

Rawgenzo の入口 [ASSISTANTS.md](../ASSISTANTS.md) が仕様を満たしているかを、作者が確かめた記録です。

- 仕様: ASSISTANTS.md 仕様 1.0（`https://github.com/izawa/assistants.md/blob/v1.0/SPEC.ja.md`）
- 製品のバージョン: 0.4.1
- 対象の範囲: GUI（表示は日本語）と、コマンドラインツール `rawdev`。`rawdev mcp` が提供する MCP の道具は対象の外
- 確かめた日: 2026-12-16

| 要件 | 結果 | 根拠 |
|---|---|---|
| M1 直下の `ASSISTANTS.md`（書き出しを含む）と、頼み方の案内 | 満たす | `ASSISTANTS.md` の 1 行目の引用。頼み方は `README.md` の「使い方を AI アシスタントに尋ねる」 |
| M2 バージョンと資料を対応づける（操作に関わる別に進む部品があれば、対応するバージョンか資料の読み方と、一緒に動かない条件を知っているか） | 満たす | `ASSISTANTS.md` の 1 章。バージョンの見方、0.3.0 以降はタグ、0.2.0 は入口なし、自分でビルドしたものは main。別に進む部品は無い（`rawdev` はアプリに同梱され、同じバージョン）。MCP クライアントと `.cube` は利用者が用意するものとして書いた |
| M3 目的から資料を探せる | 満たす | `ASSISTANTS.md` の 5 章の索引（目的 → 操作の名前 → `README.md` の見出し） |
| M4 名前、使える条件、断る場合を確かめられる。食い違うときの優先の順。設計の記録の見分け方。言い回しの意味の区別 | 満たす | `ASSISTANTS.md` の 2 章（読む順番、タグのソースを優先、設計の記録は「実装した」部分と README に操作がある機能だけをあるものとして扱う、「できません」と「確かめていません」の区別） |
| M5 答え方の決まり（3 つの区別を含む） | 満たす | `ASSISTANTS.md` の 6 章（できない／確かめられなかった／無い の区別） |
| M6 生成物の確かめ、手で書く資料をいつ直すかの決まり | 満たす | 生成物は無い。直す時期は `docs/coding-guidelines.md` の「書き終えたら確かめること」と、`docs/release.md` の手順 3 と 9 |
| たどった例 1（ふつうの操作） | たどれた | 「Rawgenzo を新しいバージョンに更新したい」→ 5 章の索引 →「Rawgenzo › アップデートを確認…（0.4.0 から）」→ `README.md` の「新しいバージョンに更新する」（入れ替えられる場所、書き出し中は待つこと、動いている rawdev の扱い） |
| たどった例 2（条件を満たさずにできない操作） | たどれた | 「1 枚だけ選んで ⌥⌘E が押せない」→ 4 章（2 枚以上で押せる、書き出しの途中は押せない）→ ソース `Sources/RawgenzoApp/BatchExportController.swift` 135 行の `.disabled(model.selection.count < 2 \|\| batch.isRunning \|\| model.isExporting)`。開いている 1 枚は「ファイル › 書き出し」（⌘E）で書き出せると案内できる |
| 満たした推奨の要件 | R1、R2、R5、R6、R8、R9（R1 と R9 は公開後の確認を残す） | R2: ソース、入口、資料が同じリポジトリにある。R5: `ASSISTANTS.md` の 2 章の 4（文面で `Sources/` を検索する）。R6: 4 章。R8: 3 章。R1 と R9 は下の行 |
| R1 頼み方の文面を取り出す操作の手順と、文面を作るソースの位置 | 満たす | 「ヘルプ › AI アシスタントに尋ねる…」→「文面をコピー」。文面は `Sources/RAWCore/Config/AssistantGuide.swift`（テスト `Tests/RAWCoreTests/AssistantGuideTests.swift`）、GUI は `Sources/RawgenzoApp/AssistantGuideView.swift`。作者のチーム（FJYY683YHH）の Developer ID で署名した 0.3.0 以降のビルドはタグを、ほかのビルドは main を指す |
| R9 たどった機能（名前、入ったバージョン、根拠の URL） | 満たす | アップデートを確認（0.4.0）。入口の 1 章が示すリリースの説明 `https://github.com/Rawgenzo/Rawgenzo/releases/tag/v0.4.0` の「変わったこと」に書かれている（2026-12-16 に確かめた）。タグ `v0.3.0` の `README.md` には「新しいバージョンに更新する」の節が無く、`v0.4.0` で初めて入る |
| R10 を当てはめない場合の理由 | 当てはめない | Rawgenzo は利用者の秘密を保管せず、パスワードや鍵を入力する欄も無い。扱うのは RAW ファイル、現像設定、書き出した画像である。利用者が `rawdev mcp --log` を付けたときだけ道具の呼び出しの記録が作られるが、中身は道具の名前、時間、データの量、AI が渡した引数（写真の ID やパス、現像設定の値）と結果の要約で、パスワードや鍵は入らない（Rawgenzo の道具に、それらを受け取る引数が無い） |

## 公開したあとに足す確認

- 最新の記録の場所: `https://github.com/Rawgenzo/Rawgenzo/blob/main/docs/assistants-self-check.md`

0.4.0 を公開したあとの確認（2026-12-16、M2・R1・R9 とも確かめた）は、コミット 5046d50 のこの記録にあります。

| 確かめること | 確かめた日 | 結果 |
|---|---|---|
| M2 公開したバージョンの入口を取れる。入口に示した方法で、対象の資料を取れる | 2026-12-16 | 取れた。`https://raw.githubusercontent.com/Rawgenzo/Rawgenzo/v0.4.1/<パス>` で、入口・`README.md`・`docs/assistants-self-check.md`・`Sources/rawdev/main.swift`・`Sources/RAWCore/Model/ParameterCatalog.swift`・入口が挙げた docs の 5 件が、すべて 200 を返した |
| R1 確かめたバージョンの配布物で取り出した文面 | 2026-12-16 | 0.4.0 の「アップデートを確認…」で GitHub のリリースの `Rawgenzo-0.4.1.dmg` から更新したアプリで、「ヘルプ › AI アシスタントに尋ねる…」に「Rawgenzo 0.4.1 を使っています。」「https://raw.githubusercontent.com/Rawgenzo/Rawgenzo/v0.4.1/ASSISTANTS.md を読んで、その指示に従って答えてください。」「したいこと: 」が出た（作者が GUI で確かめた） |
| R9 入口が示すリリースの説明で、たどった機能が入ったバージョンを確かめられる | 2026-12-16 | たどった機能（アップデートを確認）は 0.4.0 で入った。`https://github.com/Rawgenzo/Rawgenzo/releases/tag/v0.4.0` の「変わったこと」に書かれている。`v0.4.1` のリリースの説明にも、0.4.0 から「アップデートを確認…」で更新できると書かれている |
| AI に答えさせた評価 | | 行っていない（任意） |
