<div align="center">
    <img src="./App/azoo-key-skkserv/Assets.xcassets/AppIcon.appiconset/Icon-512.png" width="150" height="150">
    <h1>
        azoo-key-skkserv        
    </h1>
</div>

[AzooKeyKanaKanjiConverter](https://github.com/azooKey/AzooKeyKanaKanjiConverter)を変換に利用するskkservです。  
AzooKeyKanaKanjiConverterから参照される、ニューラルかな漢字変換システム「Zenzai」で利用するモデルは[zenz-v3.2-small](https://huggingface.co/Miwa-Keita/zenz-v3.2-small-gguf)を利用させていただいています。

zenz-v3.2-small(および比較に使った[zenz-v3.2-xsmall](https://huggingface.co/Miwa-Keita/zenz-v3.2-xsmall-gguf))はKeita Miwa ([𝕏](https://x.com/miwa_ensan))さんによって開発され、[CC-BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/deed.ja)で提供されています。
モデルはリポジトリに含めず、`scripts/fetch-model.sh` がHugging Faceの固定リビジョンから取得し、SHA-256を検証して `Core/Sources/Core/zenz-v3.gguf` に配置します。

Linux環境向けのバイナリには[llama.cpp](https://github.com/ggml-org/llama.cpp)の[Shared Object](https://github.com/ggml-org/llama.cpp/releases/tag/b4846)を同梱させていただいております。  
かつ `RUNPATH` を `$ORIGIN` にpatchさせていただいております。

## azoo-key-skkservについて

受け取った読みをAzooKeyKanaKanjiConverterで漢字変換し、候補を辞書として返すskkservです。  
これにより例えば:

- `配達業者` などそれぞれの熟語は辞書に入っているけれど、繋がったものは登録されていないケースでも候補を表示できます。
- 送り仮名が不明瞭であったりする際、送り仮名ごと入力しても候補が表示されます。
- SKKの流儀とは反しそうですが、Zenzaiの強力な変換力により、長文をそのまま変換することも可能です。
    - SKKの仕様上ユーザー辞書にそのまま登録されてしまうと思うので、その点はご注意ください。
 
### 動作イメージ

https://github.com/user-attachments/assets/614f87b9-062a-4710-92e2-f275eb80703f

## インストール

### macOS

ソースからビルドする場合(CLI・GUIとも)は、先に `scripts/fetch-model.sh` でモデルを取得してください。

macOS版はGUIアプリケーションを配布しています。([mtgto](https://github.com/mtgto)さんありがとうございます！)  
[Releases](https://github.com/gitusp/azoo-key-skkserv/releases)に `.dmg` ファイルが置いてあるので、そちらからインストールしてください。  
CLI版も配布しているので、お好みでお使いください。(GUI版の方がmacOS App Sandboxが設定されているので、より安全です。)

macSKKから使用する場合にはIncoming CharsetにEUC-JP、macSKKの応答エンコーディングにUTF-8を指定してください。

### Linux

Linux版はCLI版の配布のみです。  
[Releases](https://github.com/gitusp/azoo-key-skkserv/releases)よりご自身のarchに対応したパッケージをダウンロードし、お好きなところに配置してください。  
パッケージ内の `azoo-key-skkserv` が実行ファイルです。

#### ダイナミックライブラリについて

こちらのLinux検証環境だと `libgomp.so.1` が見つからないエラーが出ました。  
もし見つからない場合は、以下のようなコマンドでインストールしてください。

```sh
apt install libgomp1
```

## 使い方

```sh
azoo-key-skkserv [--port <port-number>] [--incoming-charset <charset>] [--inference-limit <limit>]
                 [--context none|ax] [--context-length <n>] [--context-apps <bundle-ids>]
                 [--context-deny-apps <bundle-ids>] [--rerank <n>] [--log-context-status] [--zenz-weight <path>]
                 [--help] [--version]
```

### 文脈を考慮した変換 (`--context ax`, macOS CLI版のみ)

SKKサーバープロトコルでは読みしか送られてこないため、`--context ax` を指定すると、変換要求を受けたその時点で
macOSのアクセシビリティAPIを使い、前面アプリでフォーカスされているテキスト欄のカーソル直前の文字列を読み取り、
zenz-v3の左文脈(`leftSideContext`)として渡します。例えば `はし` は「机の」の後では `端`、
`かみ` は「美容院で」の後では `髪` が先頭候補になります。

- 取得した文字列からはSKKのインライン入力中の部分(`▽よみ` / `▼候補`)を取り除き、現在の段落(空行で区切られた範囲。段落内の改行は詰める)の末尾 `--context-length` 文字(既定100)だけを使います。
- 文脈が取れない場合(未許可、ターミナル、対応していないアプリ、denylistのアプリなど)は文脈なしで変換します。
- 変換の瞬間(Space)の問い合わせでは、アプリがIMEの応答待ちで止まっているためか文脈を読めないことがほとんどです。そのときは、同じアプリで直前2秒以内に読めた文脈を使います。
- `--context-apps com.apple.TextEdit,com.apple.Notes` のようにbundle identifierを列挙すると、そのアプリからだけ読み取ります(allowlistモード、推奨)。
- `--context-deny-apps` で組み込みのdenylist(パスワードマネージャ、キーチェーンアクセス、システム設定、ターミナル類、macSKK自身)に追加できます。
- `--log-context-status` は要求ごとに「どのアプリから何文字読んだか/なぜ読まなかったか」をログに出します(文字列そのものは出しません)。
- GUI版はApp Sandboxが有効でアクセシビリティAPIを使えないため、この機能はCLI版のみです。
- macSKKはskkservの候補を辞書ファイルの候補の**後ろ**に並べるため、文脈による並べ替えが効くのはskkserv由来の候補の中だけです(辞書にない語や長い読みで効果が出やすい)。

変換エンジン単体では文脈が効くのは第1候補だけで、残りは辞書順になります。そこで文脈がある場合は、
上位 `--rerank` 個(既定8、0で無効)の候補を zenz-v3 で「文脈+読み→候補」の対数確率で採点し直して並べ替えます。

計測例 (Apple M1, release build, `--inference-limit 3`, zenz-v3.2-small, 文脈を直接与えるベンチマーク、上位3候補):

| 読み | 文脈 | 並べ替えなし | 並べ替えあり (`--rerank 8`) |
|---|---|---|---|
| はし | ご飯を食べるので | 橋 走 箸 | 箸 走 橋 |
| はし | 机の | 端 橋 走 | 端 箸 橋 |
| かみ | 美容院で | 髪 神 噛み | 髪 噛み 神 |
| いし | 本人の | 意思 医師 良し | 意思 意志 医師 |
| かえる | 池の | 変える 帰る 買える | 帰る 変える 買える |
| はかる | 体重を | 計る 図る 測る | 計る 測る 量る |
| あつい | この本は | 熱い 暑い 厚い | 熱い アツい 厚い |
| かk (送りあり) | 絵を | 描 書 辛 | 描 書 欠 |

1要求あたりの変換時間(直前と違う読みを変換する通常の場合、中央値):

| | 連続した要求 | 0.3秒以上空けた要求 |
|---|---:|---:|
| 文脈なし | 17ms | 28ms |
| 文脈あり(並べ替えあり) | 35ms | 55ms |

送りありは子音から送り仮名を補って最大2通り変換するため、これより 20〜30ms 長くなります。
しばらく入力が空くと CPU/GPU のクロックが下がるため、初回の要求は 10〜20ms 遅くなります。

コンバータは前回の結果を次の変換の制約として再利用します。読みが前回と同じ、または前方一致する場合は、その状態をリセットします(15〜25ms)。
リセットしないと文脈の変化が無視され、同じ読みの候補順も変わってしまうためです。リセットは読みが前方一致するときだけ行います。
変換オプション(絵文字の置換辞書を含む)は起動時に一度だけ作ります。以前は要求ごとに作り直していて、20〜45ms かかっていました。
AXでの文脈取得は TextEdit で 1〜10ms 程度でした(アプリが応答しない場合は 50ms で打ち切ります)。

#### アクセシビリティ権限について

システム設定 > プライバシーとセキュリティ > アクセシビリティ で、**実行ファイルそのもの**を許可してください。

- ターミナルから直接起動すると、権限はターミナルアプリ側に紐づきます(ターミナルに権限を与えることになるので非推奨)。launchd(LaunchAgent)やログイン項目から起動し、実行ファイル自身に権限を与えてください。
- 許可は実行ファイルのコード署名(ad-hoc署名の場合はcdhash)に紐づきます。**再ビルドすると許可は無効になり**、再度許可し直す必要があります(一覧には古い項目が残りますが効きません。削除して追加し直してください)。
- 置き換えるときは上書きコピー(`cp` で同じファイルを上書き)をしないでください。macOS(tccd)がそのパスの古い署名をキャッシュし続け、再許可しても「許可されていない」扱いのままになりました(削除してから配置し直しても解消せず、新しいパスに配置して許可し直すと解消しました)。更新時はバージョンごとのディレクトリなど新しいパスに配置し、古い項目を削除して新しいパスを許可してください。
- 他のツールが気軽に書き換えられない、固定のパスに置いてください。例:

```sh
v=0.4.0
sudo install -d -o root -g wheel -m 755 /usr/local/opt/azoo-key-skkserv/$v
sudo cp -R .build/release/azoo-key-skkserv .build/release/*.bundle .build/release/llama.framework /usr/local/opt/azoo-key-skkserv/$v/
sudo chown -R root:wheel /usr/local/opt/azoo-key-skkserv/$v
# 許可する実行ファイル: /usr/local/opt/azoo-key-skkserv/$v/azoo-key-skkserv
```

## セキュリティ (`--context ax`)

アクセシビリティ権限は強力(他アプリの画面内容を読める)なので、読み取りは以下に限定しています。実装は `Sources/AXLeftContext.swift` の1ファイルにまとめています。

**読むもの・タイミング**
- skkservの変換要求(`1よみ `)を受けたときだけ。常駐監視やポーリングはしません。
- 読み取り先のアプリは、システム全体のフォーカス要素から、それが取れなければ最前面ウィンドウの所有アプリ(ウィンドウ一覧からPIDだけを取得。ウィンドウ名は読まない)から決めます。
- フォーカスされているUI要素1つだけ(システム全体のフォーカス要素、取れなければ前面アプリのフォーカス要素)。UIツリーの走査、他のウィンドウ・他のアプリの読み取りはしません。
- その要素の role / subrole / 選択範囲(カーソル位置)と、カーソル直前の最大 `--context-length`+64 UTF-16単位の文字列(`kAXStringForRangeParameterizedAttribute`)だけ。テキスト欄全体の値は読みません(範囲指定の読み取りに対応していないアプリでは文脈なし)。
- AXアクション(押下・値の設定など)は一切行いません。

**読まないもの**
- パスワード欄(role/subroleが `AXSecureTextField`)。
- denylistのアプリ(1Password、Bitwarden、LastPass、KeePassXC、キーチェーンアクセス、パスワード、システム設定、ターミナル類、macSKKなど)。allowlist(`--context-apps`)を指定した場合はそれ以外のアプリすべて。

**扱い**
- 文脈と読みはログに出しません(`--log-context-status` でもアプリのbundle identifierと文字数・スキップ理由のみ)。
- 文脈はメモリ上にだけ置き、保存・送信しません。要求の処理が終われば破棄しますが、例外として直前に読めた文脈1件だけを最大2秒間保持し、変換時に同じアプリが応答しなかった場合にだけ使います。macSKKが同じ要求を繰り返し送ってくるため直近16件の変換結果を再利用していますが、そのキーには文脈そのものではなくハッシュ値だけを使います。並べ替え用のモデルも同じローカルファイルから読み込みます。変換器の学習も無効(`learningType: .nothing`)です。
- サーバーは `127.0.0.1` でだけ待ち受けます。ネットワーク通信を行うコードはありません(モデルはローカルファイルから読み込み)。
- モデルは `scripts/fetch-model.sh` が固定リビジョンから取得してSHA-256を検証します。AzooKeyKanaKanjiConverter(とそれが参照するllama.cppのxcframework)はPackage.swift/Package.resolvedでリビジョン固定です。

_EUC-JP範囲外の候補があるため `--outgoing-charset` オプションはなく、サーバーからは常にUTF-8で返します。_

### バックグラウンド実行

macOSであれば、ログイン項目にGUI版のアプリケーションを登録しておくのが楽です。  
そうでなければ、以下のようなコマンドがログイン時に実行されるようにしてください。

```sh
nohup ~/opt/azoo-key-skkserv/azoo-key-skkserv --incoming-charset EUC-JP >&/dev/null &
```

## 仕様

skkservの標準に準拠しているつもりです。  
入力の1文字目を `opcode` とし、それ以降を `operand` とした場合:

| opcode | operand  | 説明             | 出力                                                                      |
|--------|----------|------------------|---------------------------------------------------------------------------|
| 0      | なし     | コネクション破棄 | なし                                                                      |
| 1      | 見出し語 | 辞書要求         | 候補がある時: `1/{候補1}/{候補2}/.../{候補n}/\n`<br />候補がない時: `4\n` |
| 2      | なし     | サーバー情報要求 | `azoo-key-skkserv/{バージョン} `                                          |
| 3      | なし     | ホスト情報要求   | `{ホスト名}/127.0.0.1:{ポート}/ `                                         |
| 4      | 見出し語 | 補完要求         | 補完がある時: `1/{補完1}/{補完2}/.../{補完n}/\n`<br />補完がない時: `4\n` |

## 開発

```sh
scripts/fetch-model.sh          # 初回のみ。モデルを取得してSHA-256を検証
swift run azoo-key-skkserv
swift test
```

文脈による候補順の変化とレイテンシは、AXを使わずに文脈を直接与えるベンチマークで再現できます:

```sh
AZOO_BENCH=1 swift test -c release -Xswiftc -enable-testing --filter ContextBenchmark
scripts/fetch-model.sh xsmall   # xsmallと比較する場合
AZOO_BENCH=1 AZOO_BENCH_WEIGHT=$PWD/.build/models/zenz-v3.2-xsmall.gguf swift test -c release -Xswiftc -enable-testing --filter ContextBenchmark
```

このベンチマークは同じ読みを繰り返すので、毎回リセットが入ります(最悪ケースの時間)。
通常の入力に近い、違う読みが続く場合の時間は次で測れます(`AZOO_TIMING_GAP` は要求の間隔の秒数):

```sh
AZOO_TIMING=1 AZOO_TIMING_GAP=0.3 swift test -c release -Xswiftc -enable-testing --filter ComponentTiming
```

## 動作検証環境

### macOS(Apple silicon)

[macSKK](https://github.com/mtgto/macSKK)と結合して動作確認

### macOS(Intel)

動作未確認

### Ubuntu(arm64)

macOS上で動作するDockerにて、netcatで動作確認

### Ubuntu(amd64)

一応コンパイルできていそうなのですが、エミュレータだとうまく実行できていません。

## 免責

まだまだ使いながら調整したりしてる段階なので、不具合や不安定なところがあるかと思います。  
もし何かございましたら、Issueでご報告いただいたりPRを投げていただけると大変助かります🙇
