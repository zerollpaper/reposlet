# Reposlet

[English](README.md)

Reposlet は、Mac 上の Git リポジトリを見つけて、状態・履歴・差分を確認できる読み取り専用のビューアです。Finder の「Git」タグを自動で同期する機能もあります。

![Reposlet のリポジトリ一覧、コミットグラフ、ファイル差分](docs/screenshot-ja.jpg)

## 必要なもの

- macOS 14 以降
- Command Line Tools（`swiftc`。`xcode-select --install` で入る）
- アイコンを直すときだけ Xcode

## 入れ方

```bash
git clone https://github.com/zerollpaper/reposlet.git
cd reposlet
zsh install.sh            # 初回は毎日 10:00 に同期する
zsh install.sh --hour 9 --minute 30   # 毎日その時刻に同期する
```

`install.sh` は次のことをします。

1. アプリ `~/Applications/Reposlet.app` を作る。
2. launchd のジョブ `local.reposlet`（`~/Library/LaunchAgents/local.reposlet.plist`）を作り直す。
3. 0.3.0 以前を使っていた場合は、このフォルダの `excludes.txt` をアプリのデータの置き場へ移す。

書類やデスクトップなども探す場合は、システム設定 → プライバシーとセキュリティ → **フルディスクアクセス** で `~/Applications/Reposlet.app` を追加します。

旧版の Git Tag Sync を使っている場合も、同じ `zsh install.sh` で更新できます。定期同期のジョブを切り替えて同期スケジュールを引き継ぎ、除外先、ログ、前回の結果を下記の Reposlet 用のパスへ移します。移し先に同名のファイルがあれば、両方のファイルを保持します。macOS の権限を引き継ぐため、アプリ識別子は `local.git-tag-sync` を使います。

すでにクローンしている場合は、そのフォルダで `git remote set-url origin https://github.com/zerollpaper/reposlet.git` を実行すると、新しいリポジトリ URL に切り替わります。

試すだけなら `zsh install.sh --build-only /path/to/output` で `Reposlet.app` を作れます。このコマンドではインストールや定期実行の登録を行いません。

### なぜアプリを挟むか

launchd からシェルスクリプトを直接起動すると、フルディスクアクセスを付ける相手がなく、書類などのフォルダを読めません。自動の同期では Reposlet.app そのものを（`--run` 付きで）起動し、アプリに与えた許可でフォルダを読みます。

### 署名

macOS はフルディスクアクセスの許可を「アプリの署名」に対して記録します。

- **キーチェーンにコード署名用の証明書があれば**（既定の名前は「Local Code Signing」。環境変数 `REPOSLET_SIGN_ID` で変えられる）、それで署名します。アプリは「識別子＋証明書」で見分けられるので、入れ直しても許可は外れません。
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

## リポジトリを見る

Reposlet は設定したフォルダから Git リポジトリを見つけます。初期値はホームフォルダ（`~`）です。リンクされたワークツリーも対象です。サイドバーでフォルダを開くか、リポジトリ名やパスで検索します。

- **状態を確認する。** 一覧では未コミットの変更と未プッシュのコミットをアイコンと数字で表示し、リモートなしと取得済み参照なしは別々のアイコンで示します。アイコンにカーソルを合わせると詳細が表示されます。
- **一覧を絞り込む。** 検索欄の上に、未コミット・未プッシュ・リモートなしのリポジトリ数をアイコンと数字で表示します。アイコンにカーソルを合わせると状態名が表示されます。名前やパスで検索すると、検索に一致する範囲で集計します。検索欄の横で **未コミット**、**未プッシュ**、**リモートなし** を選べます。複数選ぶと、選んだ状態のいずれかに当てはまるものが表示されます。**すべて**で解除します。検索と併用しても、該当するフォルダ階層は残ります。
- **履歴を見る。** コミットグラフの上からブランチを選ぶか、すべてのブランチを表示します。線や点にカーソルを合わせると、その線が強調され、ブランチ名が表示されます。履歴と差分の間のつまみをドラッグすると表示の高さを調整できます。
- **差分を読む。** 変更ファイルをフォルダ階層から選ぶと、そのファイルの差分が開きます。**コミット**は第1親との比較、**ワークツリー**はステージ済み・未ステージ・未追跡・競合の表示、**ブランチ比較**は共通の祖先から比較先までの表示です。

「未プッシュ」では、いずれかのローカルブランチに含まれ、取得済みのどのリモートブランチにも含まれないコミットがあるリポジトリを表示します。取得済みのリモート参照がある場合に重複なく数えます。追跡先のないブランチや、今開いていないブランチも対象です。再読み込みはディスク上の Git 情報を読み直します。

### ブラウザで開く

ツールバーのリモート名やメニューから、リポジトリのページを開けます。対応サービスでは、ブランチ選択欄、コミットのハッシュ、選んだ変更ファイルの横のボタンも使えます。ローカルブランチは取得済みの追跡先を、コミットとファイルは取得済みのリモートブランチからたどれる特定のコミットを開きます。Overleaf ではプロジェクトの編集画面を開きます。

### キーボード操作

- **⌘K** でリポジトリを検索、**⌘F** で変更ファイルを検索します。
- **⌘R** でリポジトリの探索と状態の読み込みをやり直します。
- 検索欄で **↑** **↓** を押して候補を選び、**Return** で開きます。候補が1件なら Return だけで開けます。**Esc** は検索欄の文字を消します。
- **⌘,** で設定を開き、**⌃⌘S** でサイドバーを開閉します。

## Finder タグの同期

見つけたリポジトリに Finder の **Git** タグを付け、Git の管理から外れたフォルダからはタグを外します。Finder で「Git」タグを選ぶと、タグ付きのフォルダを一覧できます。探索範囲と除外設定はリポジトリ一覧と共通です。

- **前回の結果**で同期の状態、変更、警告、次回の時刻を確認できます。「今すぐ同期」と「ログ全体を開く」もここにあります。
- **タグ付きのフォルダ**には、Spotlight が見つけた Git タグ付きのフォルダが並びます。Finder で表示したり、除外したりできます。
- **設定 → 探索と除外**で、リポジトリ一覧と同期に共通の探索先・除外先を管理します。

### 自動で同期する時刻

「設定」→「Finderタグ同期」で選び、「保存」で反映します。次回の実行時刻の横の「変更…」からも同じ画面が開きます。

- **毎日**：決まった時刻に
- **一定の間隔**：起点の時刻から、1・2・3・4・6・8・12時間ごとに
- **しない**：時刻による自動同期を止める。「今すぐ同期」や、オンにしてあるログイン時の同期は使える

「ログインしたときにも同期する」も選べます。スリープ中に時刻を過ぎたときは、起きたときに同期します。そのため「N時間ごと」は、秒の間隔（`StartInterval`）ではなく、時刻を並べた指定（`StartCalendarInterval`）で launchd に登録します。設定は launchd の plist に保存され、`install.sh` を実行し直しても引き継がれます（`--hour`・`--minute` を指定したときは「毎日その時刻」になります）。

### 探索先と除外先

「探索するフォルダ」では、複数のフォルダを追加・削除できます。たとえば `~/Projects` を追加して `~` を外すと、`~/Projects` だけを探索します。探索先をすべて外すと探索とタグ同期の対象はなくなります。探索先から外したフォルダにすでに付いているタグは残ります。設定は `~/Library/Application Support/Reposlet/search-folders.json` に保存されます。

「名前が『.』で始まるフォルダを除外」は初期状態でオンです。オフにすると、そのようなフォルダも探索とタグ同期の対象になります。手動で指定した除外先と Git の内部フォルダは引き続き除外します。

「除外するフォルダ」に追加すると、そのフォルダと中の Git タグを外します。除外を解除すると、探索範囲に含まれるリポジトリは次回の同期から対象になります。

除外先は `~/Library/Application Support/Reposlet/excludes.txt` に保存されます（初回に `excludes.example.txt` から作られます）。1行に1フォルダ（`~` で始めてよい）で、空行と `#` で始まる行は読み飛ばします。手で編集してもかまいません（手で足したときは中のタグは外れないので、外したいときはアプリから追加してください）。

`~/Library` はフォルダの数がとても多く、探索時間の大半を占めます。ここにリポジトリを置いていなければ、除外したままにしておくと速くなります。

### ログ

ログは `~/Library/Logs/reposlet.log` に追記されます。1回分は「=== 開始」の行、変化（ADD・REMOVE）と警告、`SUMMARY` の行、「=== 終了（終了コード）」の行です。前回の結果は `~/Library/Application Support/Reposlet/last-run.json` に保存されます。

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
| `Sources/Repository*.swift` | リポジトリの探索、Git 情報の読み取り、ビューアの画面 |
| `excludes.example.txt` | 除外先の初期値。アプリに同梱する |
| `install.sh` / `uninstall.sh` | 入れる・取り除く |
| `VERSION` / `CHANGELOG.md` | 版（アプリの画面に出る）と変更点 |
| `Reposlet.icon` | アイコン（Icon Composer の形式）。ダーク・クリア・色合い調整の各表示に対応 |
| `Resources/` | 変換済みのアイコン（`Reposlet.icon` を直したら `tools/build-icon.sh` で作り直す。Xcode が要る）と、画面の文の訳（`*.lproj/Localizable.strings`。正本は英語なので `en.lproj` は空）。訳の漏れは `tools/check-strings.py` で調べる |

## 検証

`zsh tools/check-repositories.sh` で、一時リポジトリを使って探索、状態の絞り込み、未プッシュのコミット集計、グラフ、差分、リモートリンクを検証できます。`python3 tools/check-strings.py` で翻訳を確認できます。

## ライセンス

MIT。リポジトリ表示には RepoDeck v1.11.0（Copyright © 2026 Sergio Farfan）の部品を使用しています。[RepoDeck の MIT ライセンス](Resources/LICENSE-RepoDeck)はアプリにも同梱しています。
