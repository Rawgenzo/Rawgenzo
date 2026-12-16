# ASSISTANTS.md 仕様: 自己確認

Rawgenzo の入口 [ASSISTANTS.md](../ASSISTANTS.md) が仕様を満たしているかを、作者が確かめた記録です。

- 仕様: ASSISTANTS.md 仕様 1.1（`https://github.com/izawa/assistants.md/blob/v1.1/SPEC.ja.md`）
- 製品のバージョン: 0.4.2
- 対象の範囲: GUI（表示は日本語）と、コマンドラインツール `rawdev`。`rawdev mcp` が提供する MCP の道具は対象の外
- 確かめた日: 2026-12-16

| 要件 | 結果 | 根拠 |
|---|---|---|
| M1 直下の `ASSISTANTS.md`（書き出しを含む）と、頼み方の案内 | 満たす | `ASSISTANTS.md` の 3 行目の引用（仕様 1.1 と、その URL）。頼み方は `README.md` の「使い方を AI アシスタントに尋ねる」 |
| M2 バージョンと資料を対応づける（操作に関わる別に進む部品があれば、対応するバージョンか資料の読み方と、一緒に動かない条件を知っているか）。タグを作る前に、入口に書いた URL の型で、前のバージョンか開発中のブランチの資料を取れる | 満たす | `ASSISTANTS.md` の 1 章。バージョンの見方、0.3.0 以降はタグ、0.2.0 は入口なし、自分でビルドしたものは main（タグの読み直しは配布したバージョンの利用者に限る）。`rawdev` はバージョンを表示せず、アプリと同じバージョンと書いた。別に進む部品は無い（`rawdev` はアプリに同梱）。MCP クライアントと `.cube` は利用者が用意するものとして書いた。タグを作る前の取得: 2026-12-16 に `https://raw.githubusercontent.com/Rawgenzo/Rawgenzo/v0.4.1/<パス>` で入口・`README.md`・`docs/assistants-self-check.md`・`Sources/rawdev/main.swift`・`Sources/RAWCore/Model/ParameterCatalog.swift` を、`…/main/ASSISTANTS.md` で入口を取れた（すべて 200） |
| M3 目的から資料を探せる | 満たす | `ASSISTANTS.md` の 5 章の索引（目的 → 操作の名前 → `README.md` の見出し） |
| M4 入口からたどれる資料で、名前、使える条件、断る場合を確かめられる。食い違うときの優先の順が入口にある。設計の記録に経緯や今後の予定が混ざる場合は、その見分け方が入口にある。「扱わない」などの言い回しを使う場合は、その意味を区別している | 満たす | `ASSISTANTS.md` の 2 章（読む順番、1 章で決めた資料のソースを優先、設計の記録は「実装した」部分と README に操作がある機能だけをあるものとして扱う、「できません」と「確かめていません」の区別） |
| M5 答え方の決まり（どのバージョンについて答えたか、実在する名前と操作の順、条件とできない理由、根拠）が入口にある。できないと分かった場合、資料が足りず確かめられなかった場合、似た別の機能を勧める場合の 3 つを区別している | 満たす | `ASSISTANTS.md` の 6 章。1〜4 項がバージョン・名前と順・条件と理由・根拠。5 項が「できない」と「確かめられなかった」の区別（「無い」と答えてよい場合も書いた）。6 項が、似た別の機能を勧めるときは別の機能だと分かるように書くこと |
| M6 生成物がある場合は、作り直した結果と一致するかを確かめる段取りがリリースの手順にあるか、リリースのときに製品と同じソースから作る。手で書く資料は、いつ直すかの決まりを公開している | 満たす | 生成物は無い。直す時期は `docs/coding-guidelines.md` の「書き終えたら確かめること」と、`docs/release.md` の手順 3 と 9 |
| たどった例 1（ふつうの操作） | たどれた | 「Rawgenzo を新しいバージョンに更新したい」→ 5 章の索引 →「Rawgenzo › アップデートを確認…（0.4.0 から）」→ `README.md` の「新しいバージョンに更新する」（入れ替えられる場所、書き出し中は待つこと、動いている rawdev の扱い） |
| たどった例 2（条件を満たさずにできない操作。条件で断る操作の無い製品に限り、無い機能） | たどれた | 「1 枚だけ選んで ⌥⌘E が押せない」→ 4 章（2 枚以上で押せる、書き出しの途中は押せない）→ ソース `Sources/RawgenzoApp/BatchExportController.swift` 139 行の `.disabled(model.selection.count < 2 \|\| batch.isRunning \|\| model.isExporting)`。開いている 1 枚は「ファイル › 書き出し」（⌘E）で書き出せると案内できる |
| 満たした推奨の要件 | R1、R2、R5、R6、R8、R9（R1 は公開後の確認を残す） | R2: ソース、入口、資料が同じリポジトリにある。R5: `ASSISTANTS.md` の 2 章の 4（文面の変わらない部分で `Sources/` を検索する。macOS が作る文はソースに無いことがある）。R6: 4 章。R8: 3 章。R1 と R9 は下の行 |
| R1 頼み方の文面を取り出す操作の手順と、文面を作るソースの位置。文面を入口のバージョンの読み方と読み合わせた場合は、その結果 | 満たす | 「ヘルプ › AI アシスタントに尋ねる…」→「文面をコピー」。文面は `Sources/RAWCore/Config/AssistantGuide.swift`（テスト `Tests/RAWCoreTests/AssistantGuideTests.swift`）、GUI は `Sources/RawgenzoApp/AssistantGuideView.swift`。読み合わせ: 作者のチーム（FJYY683YHH）の Developer ID で署名した 0.3.0 以降のビルドの文面はタグ `v<バージョン>` の入口を指し、入口の 1 章の「0.3.0 以降はタグ」と合う。ほかのビルドの文面は main の入口を指して「main の資料から答えてください」と頼み、1 章の「自分でビルドした利用者は読み直さずに main を読む」「文面が main を頼んでいるときも main を読む」と合う |
| R9 たどった機能（名前、入ったバージョン、根拠の URL）。変更点がまだ公開されていない機能を選んだ場合は、機能の名前と「公開後に確かめる」 | 満たす | アップデートを確認（0.4.0）。入口の 1 章が示すリリースの説明 `https://github.com/Rawgenzo/Rawgenzo/releases/tag/v0.4.0` の「変わったこと」に書かれている（公開済みの説明で、2026-12-16 に確かめた）。タグ `v0.3.0` の `README.md` には「新しいバージョンに更新する」の節が無く、`v0.4.0` で初めて入る |
| R10 を当てはめない場合の理由 | 当てはめない | Rawgenzo は利用者の秘密を保管せず、パスワードや鍵を入力する欄も無い。扱うのは RAW ファイル、現像設定、書き出した画像である。利用者が `rawdev mcp --log` を付けたときだけ道具の呼び出しの記録が作られるが、中身は道具の名前、時間、データの量、AI が渡した引数、結果の要約である。Rawgenzo の道具が受け取る引数は写真の ID やパス、現像設定の値で、パスワードや鍵を受け取る引数は無い。ただし、引数は道具が受け取らないものも含めて AI が渡したまま記録されるので、AI が秘密を引数に書いた場合は記録に残る（`Sources/OperationSurface/MCPServer.swift` の `record.arguments`） |

対象の操作と索引の照合: メニューの項目（`Sources/RawgenzoApp/RawgenzoApp.swift` のメニュー、`CompositionGuideUI.swift` の `GuideMenuItems`、`BatchExportController.swift` の `BatchExportMenuItem`、`Update/UpdateView.swift` の `CheckForUpdatesMenuItem`）を拾い、5 章の索引と 1 章に照らした（2026-12-16）。索引から漏れた項目は無かった。別のソフトウェアを呼び出す操作は、アップデートの「リリースのページを開く」（既定のブラウザ）と、まとめて書き出したあとの「Finderで表示」の 2 つで、どちらもバージョンの条件は無い。

## 公開したあとに足す確認

- 最新の記録の場所: `https://github.com/Rawgenzo/Rawgenzo/blob/main/docs/assistants-self-check.md`

0.4.1 を公開したあとの確認（2026-12-16、M2・R1・R9 とも確かめた）は、コミット c6b4d6e のこの記録にあります。そのときの仕様は 1.0 です。

| 確かめること | 確かめた日 | 結果 |
|---|---|---|
| M2 公開したバージョンの入口を取れる。入口に示した方法で、対象の資料を取れる。本体とは別のバージョンで読む部品の資料は、確かめた時点で配っている部品のバージョンのものを取り、そのバージョンを書く | 2026-12-16 | 取れた。`https://raw.githubusercontent.com/Rawgenzo/Rawgenzo/v0.4.2/<パス>` で、入口・`README.md`・`docs/assistants-self-check.md`・`Sources/rawdev/main.swift`・`Sources/RAWCore/Model/ParameterCatalog.swift`・入口が挙げた docs の 5 件が、すべて 200 を返した。取れた入口の書き出しは仕様 1.1 だった。別のバージョンで読む部品は無い |
| R1 確かめたバージョンの配布物で取り出した文面 | 2026-12-16 | 0.4.1 の「アップデートを確認…」で GitHub のリリースの `Rawgenzo-0.4.2.dmg` から更新したアプリで、「ヘルプ › AI アシスタントに尋ねる…」に「Rawgenzo 0.4.2 を使っています。」「https://raw.githubusercontent.com/Rawgenzo/Rawgenzo/v0.4.2/ASSISTANTS.md を読んで、その指示に従って答えてください。」「したいこと: 」が出た（作者が GUI で確かめた） |
| AI に答えさせた評価 | | 行っていない（任意） |
