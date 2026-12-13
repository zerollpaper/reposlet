# Git Tag Sync

[English](README.md)

Git のリポジトリになっているフォルダに、Finder の「Git」タグを自動で付けておく macOS 用のアプリです。Git の管理から外れたフォルダからは、タグを外します。決まった時刻に launchd から同期し、結果はアプリの画面で見られます。リポジトリの一覧から、Mac上のGitリポジトリの履歴と差分も確認できます。

Finder で「Git」タグを選ぶと、Mac の中のリポジトリが一覧できます。

## しくみ

- ホームフォルダ全体から、`.git`（フォルダでもファイルでもよい）があるフォルダを探し、「Git」タグを付けます。
- 「Git」タグが付いているのに `.git` がなくなったフォルダからは、タグを外します。
- 除外先の中と、名前が `.` で始まるフォルダの中は、探さず、タグを付けも外しもしません。`.` で始まるフォルダには、ツールが内部で作るリポジトリ（エディタやAIツールの履歴、`~/.nvm` など）が多いためです。
- 処理はすべてアプリの中で行います。フォルダは `find` と同じ OS の仕組み（`fts`）でたどり、Finder のタグは macOS の機能で読み書きし、タグの付いたフォルダは Spotlight の API（`MDQuery`）で探します。`~/Library` を除けば、1回の同期は0.5秒ほどです。自動同期の時刻は `launchctl` で登録します。リポジトリの情報は Command Line Tools の Git（`/usr/bin/git`）で読み取ります。

## 必要なもの

- macOS 14 以降
- Command Line Tools（`swiftc`。`xcode-select --install` で入る）
- アイコンを直すときだけ Xcode

## 入れ方

```bash
git clone https://github.com/zerollpaper/git-tag-sync.git
cd git-tag-sync
zsh install.sh            # 初回は毎日 10:00 に同期する
zsh install.sh --hour 9 --minute 30   # 毎日その時刻に同期する
```

`install.sh` は次のことをします。

1. アプリ `~/Applications/Git Tag Sync.app` を作る。
2. launchd のジョブ `local.git-tag-sync`（`~/Library/LaunchAgents/local.git-tag-sync.plist`）を作り直す。
3. 0.3.0 以前を使っていた場合は、このフォルダの `excludes.txt` をアプリのデータの置き場へ移す。

入れたあと、システム設定 > プライバシーとセキュリティ > **フルディスクアクセス** の「＋」で `~/Applications/Git Tag Sync.app` を追加してください。これがないと、書類・デスクトップ・ダウンロードなどを探せません。

### なぜアプリを挟むか

launchd からシェルスクリプトを直接起動すると、フルディスクアクセスを付ける相手がなく、書類などのフォルダを読めません。自動の同期では Git Tag Sync.app そのものを（`--run` 付きで）起動し、アプリに与えた許可でフォルダを読みます。

### 署名

macOS はフルディスクアクセスの許可を「アプリの署名」に対して記録します。

- **キーチェーンにコード署名用の証明書があれば**（既定の名前は「Local Code Signing」。環境変数 `GIT_TAG_SYNC_SIGN_ID` で変えられる）、それで署名します。アプリは「識別子＋証明書」で見分けられるので、入れ直しても許可は外れません。
- **なければアドホック署名**になります。アプリは中身のハッシュで見分けられるので、入れ直すたびに、フルディスクアクセスを「−」で消して「＋」で追加し直す必要があります（オンのまま残っている項目は古い署名に対するもので、切り替えても効きません）。

自己署名の証明書は、次のコマンドで作れます（10年有効）。Homebrew の OpenSSL 3 以降では、そのままの形式だとキーチェーンに取り込めないので、`-certpbe`・`-keypbe`・`-macalg` で古い形式にしています。

```bash
D=$(mktemp -d) && cd "$D"
printf '[req]\ndistinguished_name=dn\nx509_extensions=ext\nprompt=no\n[dn]\nCN=Local Code Signing\n[ext]\nbasicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\n' > cert.cnf
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config cert.cnf -keyout key.pem -out cert.pem
PW=$(openssl rand -hex 16)
openssl pkcs12 -export -certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES -macalg sha1 -inkey key.pem -in cert.pem -name "Local Code Signing" -out id.p12 -passout "pass:$PW"
security import id.p12 -k ~/Library/Keychains/login.keychain-db -P "$PW" -T /usr/bin/codesign
cd / && rm -rf "$D"
```

`security find-identity -p codesigning` に「Local Code Signing」が `CSSMERR_TP_NOT_TRUSTED` 付きで出ますが、署名にもフルディスクアクセスにも問題ありません。

## 使い方

左のサイドバーには、タグ同期と同じ範囲・除外設定で見つけたリポジトリが並びます。フォルダを開くか、名前やパスで検索できます。リポジトリを選ぶと、右にコミットグラフと差分が開きます。右上のリモート名、または「リモート」メニューから、対応するページをブラウザで開けます。履歴の上にあるメニューでブランチを絞り込めます。サイドバーでは、未コミットの変更、ローカルにのみあるコミット、リモートなし、取得済み参照なしを区別できます。

対応サービスでは、ブランチ選択メニュー、コミットのハッシュ、選択中のファイル名の横にあるボタンから、ブラウザで開けます。ローカルブランチのリンク先は取得済みの追跡先です。コミットとファイルは、取得済みのリモートブランチからたどれるコミットを指定して開きます。

上部には選択中のリポジトリ名とパスが表示されます。ツールバー左のボタンでサイドバーを開閉できます。履歴と差分の間のつまみをドラッグすると表示の高さが変わります。

⌘K でリポジトリを検索し、⌘F で変更ファイルを名前やパスで絞り込めます。⌘R でリポジトリを再読み込みします。検索欄で ↑ または ↓ を押して候補を選び、Return で開きます。候補が1件なら Return だけで開けます。Esc で絞り込みを解除します。

サイドバーの **Finderタグ** から、タグ同期の管理画面に移動できます。

- **前回の結果**：状態（正常／警告あり／完了せず）と日時、件数（そのまま・付けた・外した）、変化があったフォルダ、警告、その回のログ。読めない場所があったときは、フルディスクアクセスの案内が出ます。
- **タグ付きのフォルダ**：今「Git」タグが付いているフォルダの一覧（Spotlight で探す）。Finder で表示したり、除外に追加したりできます。

**Git Tag Sync → 設定…**（⌘,）またはサイドバーの歯車で、閲覧中のリポジトリを開いたまま設定できます。「一般」で言語を、「Finderタグ同期」で同期スケジュールを変更できます。

「探索と除外」には、リポジトリ一覧とタグ同期に共通の探索範囲と除外先の一覧があります。「フォルダを追加…」と「−」で編集できます。**除外に追加すると、そのフォルダと中の「Git」タグを外します**。除外から外すと、次の同期で中のリポジトリにタグが付きます。

ローカルにのみあるコミットは、全ローカルブランチからたどれて、取得済みのどのリモート参照からもたどれないコミットを重複なく数えます。追跡先のないブランチや、今開いていないブランチも対象です。プッシュ済みのブランチが `main` に未取り込みでも、この集計は0件になります。再読み込みでディスク上の状態を読み直します。画面からの操作は読み取り専用で、リモートへの通信は行いません。

コミットやブランチの組み合わせを選ぶと、差分欄の左に変更ファイルがフォルダ階層で並びます。フォルダ名の横に配下の変更件数が表示され、クリックで開閉できます。ファイルを選ぶと右にその差分が開きます。コミットは第1親と比較し、ブランチ比較では共通の祖先から比較先の先端までを表示します。「ワークツリー」では変更ファイルをステージ状況ごとにまとめます。

「前回の結果」の上部には、次回の実行時刻、「変更…」（自動で同期する時刻を変える）、「ログ全体を開く」（コンソールで開く）、「今すぐ同期」（アプリの中ですぐに同期し、同じログに書き足す）があります。

### 自動で同期する時刻

「設定」→「Finderタグ同期」で選び、「保存」で反映します。次回の実行時刻の横の「変更…」からも同じ画面が開きます。

- **毎日**：決まった時刻に
- **一定の間隔**：起点の時刻から、1・2・3・4・6・8・12時間ごとに
- **しない**：「今すぐ同期」を押したときだけ

「ログインしたときにも同期する」も選べます。スリープ中に時刻を過ぎたときは、起きたときに同期します。そのため「N時間ごと」は、秒の間隔（`StartInterval`）ではなく、時刻を並べた指定（`StartCalendarInterval`）で launchd に登録します。設定は launchd の plist に保存され、`install.sh` を実行し直しても引き継がれます（`--hour`・`--minute` を指定したときは「毎日その時刻」になります）。

### 除外先

`~/Library/Application Support/Git Tag Sync/excludes.txt` に保存されます（初回に `excludes.example.txt` から作られます）。1行に1フォルダ（`~` で始めてよい）で、空行と `#` で始まる行は読み飛ばします。手で編集してもかまいません（手で足したときは中のタグは外れないので、外したいときはアプリから追加してください）。

`~/Library` はフォルダの数がとても多く、探索時間の大半を占めます。ここにリポジトリを置いていなければ、除外したままにしておくと速くなります。

### ログ

ログは `~/Library/Logs/git-tag-sync.log` に追記されます。1回分は「=== 開始」の行、変化（ADD・REMOVE）と警告、`SUMMARY` の行、「=== 終了（終了コード）」の行です。前回の結果は `~/Library/Application Support/Git Tag Sync/last-run.json` に保存されます。

### 言語

アプリの画面とログは、英語と日本語に対応しています。既定では macOS の言語設定に合わせます。このアプリだけ言語を変えたいときは、「設定」→「一般」→「言語」で選びます（「システムに合わせる」「English」「日本語」）。画面はその場で切り替わり、自動の同期のログもその言語で書かれます。`install.sh` と `uninstall.sh` は `LANG`（空なら macOS の言語設定）に従います。

## 取り除き方

```bash
zsh uninstall.sh                 # 「Git」タグは残す
zsh uninstall.sh --remove-tags   # 先に、ホームフォルダの中の「Git」タグをすべて外す
```

launchd のジョブ、アプリ、前回の結果を消します。除外先の一覧とログは残します。フルディスクアクセスの一覧に残った項目は「−」で消してください。

## ファイル

| ファイル | 役割 |
|---|---|
| `Sources/main.swift` | アプリ。`--run` で起動されると画面を出さずに同期して結果を保存する（自動の同期が使う）。`--untag フォルダ` で、そのフォルダと中の「Git」タグを外す（`uninstall.sh --remove-tags` が使う）。引数なしで開くと画面を出す |
| `excludes.example.txt` | 除外先の初期値。アプリに同梱する |
| `install.sh` / `uninstall.sh` | 入れる・取り除く |
| `VERSION` / `CHANGELOG.md` | 版（アプリの画面に出る）と変更点 |
| `GitTagSync.icon` | アイコン（Icon Composer の形式）。ダーク・クリア・色合い調整の各表示に対応 |
| `Resources/` | 変換済みのアイコン（`GitTagSync.icon` を直したら `tools/build-icon.sh` で作り直す。Xcode が要る）と、画面の文の訳（`*.lproj/Localizable.strings`。正本は英語なので `en.lproj` は空）。訳の漏れは `tools/check-strings.py` で調べる |

## 検証

`zsh tools/check-repositories.sh` で、一時リポジトリを使って探索、ワークツリーの状態、コミット集計、グラフ、差分を検証できます。

## ライセンス

MIT。リポジトリ表示には RepoDeck v1.11.0（Copyright © 2026 Sergio Farfan）の部品を使用しています。[RepoDeck の MIT ライセンス](Resources/LICENSE-RepoDeck)はアプリにも同梱しています。
