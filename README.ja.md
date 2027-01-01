[English](README.md) / [日本語](README.ja.md)

# Boombox Tools

**Macの「ミュージック」から、ラジカセなどで聴くためのSDカード・USBメモリーを作るコマンド集です。**

音楽配信ストアで購入した曲や、手持ちのCDから取り込んだ曲を「ミュージック」でまとめて管理します。聴きたいアルバムやプレイリストを選ぶと、Boombox Toolsで曲順を保ったまま書き出し、MP3に変換してカードに収められます。複数のアルバムを混ぜて聴くときは、書き込み時に全曲をシャッフルできます。

CDの取り込みや曲情報、プレイリストの編集には「ミュージック」を使います。取り込み、録音、複製が認められた音源をお使いください。

## はじめに

この文書は Boombox Tools `1.4.0` の使い方です。パッケージには、音源の登録からSDカード・USBメモリーへの書き込みまでを扱う[10コマンド](#収録コマンド)が含まれます。Apple Silicon搭載MacとmacOS 27以降が対象です。

[必要なソフトウェアと権限](ENVIRONMENT.ja.md)を確認してください。

表紙の処理にはmacOSの標準機能を使用します。FFmpeg、yt-dlpはHomebrewが依存関係として導入します。[機器ごとの設定例](#取扱説明書から設定を決める)と[動作確認の範囲](#確認できている範囲)を確認し、再生機器が対応する形式を選んでください。

Homebrewは、Macでソフトウェアのインストールや更新に使うツールです。初めて使う方は、[Homebrewの公式サイト](https://brew.sh/ja/)の手順に沿ってインストールし、最後に表示される案内に従って初期設定を済ませてください。

ターミナルで `brew --version` を実行し、バージョンが表示されれば準備完了です。

### Homebrewでインストールする

公開リポジトリの `Formula/boombox-tools.rb` を確認し、このFormulaを信頼する場合に実行してください。ソースと同じリポジトリを使うため、初回はGitのURLも指定します。

```sh
brew tap vasco9244/boombox-tools https://github.com/vasco9244/boombox-tools.git
brew trust --formula vasco9244/boombox-tools/boombox-tools
brew install vasco9244/boombox-tools/boombox-tools
brew test vasco9244/boombox-tools/boombox-tools
```

10コマンドをまとめて導入します。FFmpegとyt-dlpはHomebrewが依存関係として管理します。

### 1.0.1からの更新と削除

作業中のコマンドをすべて終了してから更新してください。登録済みのtapをそのまま使えます。

```sh
brew update
brew upgrade vasco9244/boombox-tools/boombox-tools
brew test vasco9244/boombox-tools/boombox-tools
boombox-config --version
```

削除には `brew uninstall vasco9244/boombox-tools/boombox-tools` を使います。

### ソースから試す

[ビルド手順](BUILD-SPEC.ja.md)を終えた後、リポジトリのルートで次のコマンドを実行します。開いているターミナルでビルドしたコマンドを使えます。

```sh
export PATH="$PWD/build/dev-current/bin:$PATH"
boombox-tracks --version
```

### 予定と進み具合を確認する

作業音源のフォルダで `boombox-convert --dry-run` を実行すると、音源を増やさずに変換・無変換・対象外・既存の出力を確認できます。媒体は不要です。実際の保存時には改めて音源を検査します。

プログラムからは各コマンドの `--capabilities` で対応範囲を確認できます。対応する操作では先頭に `--events` を付けると、進捗、曲ごとの結果、保存先を順次JSONで取得できます。`boombox-writesd --events --dry-run` は接続済み媒体の計画確認専用です。[対応表と実例](EVENTS.ja.md)を参照してください。

## 表示とプレイリスト設定

```bash
boombox-config --preferences
boombox-config --playlist-album-artist "DJ Mix"
boombox-tracks --playlist "Mix"
boombox-config --clear-playlist-album-artist
```

CLIの表示は英語です。曲名、パス、機器名などの原文は維持します。許可画面の言語はmacOSが選びます。`--quiet` は進捗を簡略化し、`--verbose` は明細を増やします。どちらも操作の前に置きます。警告・失敗・確認は省略しません。`--preferences` は `playlist_album_artist` と `artist_configured` を示します。旧 `language` キーは無視し、読み取り時はファイルを変更せず次の設定保存時に取り除きます。

`boombox-config` の artist で、初回はMacのフルネームを候補に表示します。使いたい名前を入力して y で確定するまで採用しません。別名を使えます。`playlist_album_artist` を設定しない場合は `Various Artists` です。音源のタグは他の人にも見えます。設定操作は1回に1つ指定します。

## プレイリストから1枚作る

### プレイリストを1枚のアルバムにする

```bash
boombox-config --playlist-album-artist "DJ Mix"
boombox-export --playlist "Mix"
boombox-record --playlist "Mix"
```

同じ新規作業フォルダで実行します。録音から始めても構いません。アルバム名はプレイリスト名、アルバムアーティストは選曲者（未設定なら `Various Artists`）。コンピレーションを有効にし、ディスク1/1、トラックは元の位置/総曲数にします。曲ごとのアーティスト、曲名、表紙を残します。選曲・再生範囲が変わった場合は新しい保存先を使ってください。同じ作業では初回に確定した名前を使います。原本は変更せず、タグのために再エンコードしません。M3U8は自動作成・更新せず、既存ファイルにも触れません。[詳細](PLAYLIST-SPEC.ja.md)を参照してください。

タグが `mdta` 方式のM4Aは、区間指定の有無にかかわらずコンピレーションに書き出せません。原本と完成分は残ります。録音を再開する前に、書き出し分を含む完成音源と `.playlist-<ID>.json` をそろえてください。記録が失われたときは同じ作業のバックアップを復元するか、空の別フォルダでやり直します。

### 1. 曲順と書き出せる曲を確認する

「ラジカセ用」を「ミュージック」で作ったプレイリスト名に置き換えます。

```sh
boombox-tracks --playlist "ラジカセ用"
boombox-export --dry-run --playlist "ラジカセ用"
```

### 2. 作業フォルダに書き出し、MP3に変換する

以下は、書き出す曲がM4A・FLAC・MP3の場合の例です。毎回新しいフォルダを作り、前のカード用に用意した曲が混ざるのを防ぎます。

```sh
(
  set -e
  folder=$(mktemp -d "$HOME/Music/Boombox.XXXXXXXX")
  printf '作業フォルダ  %s\n' "$folder"
  cd "$folder"
  boombox-export --playlist "ラジカセ用"
  boombox-convert
)
```

例えば `001 曲名.m4a` から `converted/001 曲名.mp3` ができます。サブフォルダの構成と曲番号は維持します。元の音源や既存のMP3は上書きしません。

変換元の直下にある `converted/` は検索しません。旧出力先の `work/` は普通の入力フォルダとして検索します。以前の出力を含めたくない場合は、対象を絞って `--dry-run` で確認してください。

変換後は、元の作業フォルダで表示されたコマンドを実行すると、変換結果だけの書き込み予定を確認できます。例えば既定のMP3なら `(cd ./converted && boombox-writesd --dry-run)` です。変換を実行しただけで媒体の検査や書き込みが始まることはありません。すべてスキップの場合は、既存の音源を使用してよいか確認してください。

機器設定の条件を満たすMP3は **そのままファイルごとコピー** します。サンプリング周波数などが上限を超える場合は、設定で許される範囲でMP3を再圧縮します。新しくエンコードする曲は保存前に最後まで復号します。ピークが0 dBFSを超えた曲だけ、元音源から音量を下げて変換し直します。補正量と超過数は曲ごとに表示します。録音済みのALACはそのまま使えます。[検査の範囲と失敗時の扱い](SD-CARD.ja.md#ピーク検査)も確認してください。

変換中は元音源の編集や差し替えを避けてください。処理中の1曲分の一時コピーを作り、元音源の変更を検出した曲は保存せずに次へ進みます。元音源を確認してから再実行すると、完成済みのMP3はそのまま残ります。

同じ場所に `曲.m4a` と `曲.flac` がある場合など、保存名が衝突する曲は変換できません。エラーに表示された入力を確認してください。出力位置にフォルダやリンクがある場合も成功扱いにしません。

読み取り専用のフォルダに既存のMP3があればそのまま残します。変換・無変換コピーのどちらでも、入力に記録された音声の総数やデータサイズから欠落を検出した曲は保存しません。保存できなかった曲は失敗に数え、他の曲の処理を続けます。カードへ書き込む前に、最後の集計で失敗がないか確認してください。

録音する曲がある場合は、変換前に同じ作業フォルダで[試し録音と全長録音](LIBRARY.ja.md#再生音を録音する)を行います。録音時は曲ごとにピークを確認し、24bitに収まらない曲だけ全チャンネルを一緒に減衰させます。すでに音が割れたファイルの修復はできません。

### 録音も加える場合

変換の前に、同じ作業フォルダで次の順に実行します。書き出しと録音は逆順でも使えます。

```sh
boombox-export --playlist "ラジカセ用"
boombox-record --dry-run --playlist "ラジカセ用"
boombox-record --playlist "ラジカセ用"
boombox-convert
```

**書き出しと録音の間でフォルダを空にしないでください。** プレイリストは1枚のアルバムにまとまります。中断したときはセッションJSON、完了記録、完成曲と作業データを残し、表示されたセッションJSONを `boombox-record --resume` に渡します。

書き出し・録音時に表紙がなければ、同じ曲の「ミュージック」の画像を探します。JPEGは再圧縮せず、PNG・WebPは白背景のJPEGにします。画像だけの失敗は警告し、音声と元の画像を保ちます。表紙を取得する間に作業中の音源が別のファイルに替わった場合、その曲の保存を中止し、完成記録にも追加しません。以前の出力の無変換コピーには画像を追加しません。補完し直す場合は、新しい空フォルダで書き出し・録音からやり直します。

### AACで保存したいとき

`boombox-config --new Stereo` で無変換のみ `n`、形式 `aac`、無変換の追加形式なし、ビットレート上限なし、順序 `ascending`、実際の媒体名（例 `STEREO`）を設定します。既定の機器に192 kbpsの上限があると、フォルダを変えただけでは上限が残るため、機器ごとに設定を指定します。`boombox-convert --profile Stereo --dry-run` で確認し、`boombox-convert --profile Stereo` を実行すると、ALACとFLACからAAC-LC（目標256 kbps）を作ります。すでにAACのM4Aなら、ビットレートを変えずにファイルごとコピーします。MP3の入力はこのモードでは対象外です。`converted/001 曲名.m4a` と `converted/001 曲名.mp3` は共存できます。書き込み時にも同じ形式を指定してください。

どちらのモードでも無変換コピーではタグ・ジャケットも含めて元の内容を保ちます。復号ピークが0 dBFSを超えても警告だけで、音量は変えません。WAV・AIFFは対象外です。[形式別の処理と注意点](SD-CARD.ja.md)を参照してください。

### 機器に合わせる

設定がない場合はMP3 VBR V0、媒体名 `SCR-B2`、昇順・階層維持です。機器ごとに別の作業フォルダを用意してください。

AAC・MP3をFLAC・ALACへ変換することはできません。無変換の条件に合わず変換も許されない曲は除外されます。意図した除外と、破損や保存失敗を区別して集計を確認します。作り直しは利用者が管理します。最初からの場合は新しい空フォルダを用意し、変換だけの場合は必要なファイルを退避して `converted/` を整理してください。自動クリアはありません。変換も書き込みも実ファイルを直接調べます。前工程の履歴は不要で、前回分や中断時のファイルも条件に合えば含まれます。

FLAC対応機の例では `boombox-config --new HiRes` で最初に無変換のみを `n` とし、形式を `flac`、無変換を `aac,mp3`、媒体名を `MUSIC` にします。例では上限を96 kHz・24 bit、順序を `ascending` にします。実際は機器の説明書に合わせてください。`HiRes` は設定の名前です。

```sh
boombox-config --show HiRes
boombox-config --register HiRes
boombox-convert --profile HiRes --dry-run
boombox-convert --profile HiRes
(cd converted && boombox-writesd --profile HiRes --ascending --dry-run)
```

`boombox-config --path` で保存先を確認できます。初回保存時に `~/.config/boombox-tools/config.json` を作ります。絶対パスの `XDG_CONFIG_HOME` があればその下の `boombox-tools/config.json` を使います。更新・削除・再導入でも設定は残ります。初期化は `boombox-config --reset` で確認後に行います。移行には[設定の書き出しと取り込み](CLI-SPEC.ja.md#個人設定)を使い、媒体は再確認してください。

### 取扱説明書から設定を決める

まず機器の取扱説明書で、使える媒体、容量・ファイルシステム、音声形式、周波数、ビット深度、ビットレート、フォルダの階層と曲数制限を確認します。次は説明書に仮にこう書かれていた場合の設定例です。動作を確認した条件は[確認できている範囲](#確認できている範囲)に記載しています。

| 利用例 | 説明書にある条件の例 | 個人設定の例 |
| --- | --- | --- |
| ラジカセでSDカードを再生 | MP3、全曲を直下に置く | 形式 `mp3`、順序 `shuffle` で直下に連番を付ける |
| カーオーディオでUSBメモリーを再生 | MP3、192 kbps以下、48 kHz以下、2ch | 形式 `mp3`、目標と上限をともに192、周波数上限48000、チャンネル `stereo` |
| デジタルオーディオプレーヤー（DAP）にSDカードを入れる | FLACは96 kHz・24 bitまで、AACとMP3にも対応 | 形式 `flac`、周波数上限96000、深度上限24、無変換に `aac,mp3` |
| コンポでUSBメモリーを再生 | AAC-LCのM4A、アルバムごとにフォルダ分け | 形式 `aac`、順序 `ascending`。元のフォルダ構成を維持 |

カーオーディオの例では、`boombox-config --new Car` を実行し、最初に無変換のみを `n` として、表の値とUSBメモリーの実際のボリューム名（例 `CAR`）を入力します。無変換の追加形式は `-`、順序は `ascending` です。元の階層が機器の制限に収まるように作業フォルダを用意します。登録時は接続した媒体の情報を確認して `REGISTER` を入力します。登録と計画の確認では消去しません。

```sh
boombox-config --show Car
boombox-config --register Car
boombox-convert --profile Car --dry-run
boombox-convert --profile Car
(cd converted && boombox-writesd --profile Car --ascending --dry-run)
```

MP3の目標だけを192にすると、すでにある320 kbpsのMP3は無変換です。再生機器の制限が192なら上限も設定します。新規AACの目標は256 kbpsです。これより低い上限では別形式を選ぶか、条件を満たす既存音源だけを扱う無変換モードを使います。変換後の実測値が書き込み条件から外れた曲は失敗として保存しません。

### 3. SDカード・USBメモリーに書き込む

**消去を承認するとSDカード・USBメモリー上の利用者データが隠し項目も含めて削除されます。** 必要なデータを退避し、専用のカードを用意してください。未設定なら書き込み先は `/Volumes/SCR-B2` です。下表の「計画確認」で、対象の媒体名、曲順と消去範囲を確認してください。

先ほど表示された作業フォルダの `converted` をターミナルで開き、機器と順序に合う行を1つ選びます。書き込み時は同じコマンドから `--dry-run` だけを外します。すでにMP3がそろっていれば、そのフォルダから始められます。親から実行すると、元音源・旧 `work/`・`converted/` が一緒に選ばれることがあります。

0曲の場合は媒体を識別した後、媒体の内容を調べず終了します。コピー元に音源があるか、形式・上限・プロファイルが合っているか確認してください。対象がある場合は書き込み先の検査が始まります。既存の曲数が多いと時間がかかります。

| 機器と形式 | 計画確認 | 確認後に書き込む |
| --- | --- | --- |
| Car · MP3 | `boombox-writesd --profile Car --ascending --dry-run` | `boombox-writesd --profile Car --ascending` |
| Car · MP3 | `boombox-writesd --profile Car --descending --dry-run` | `boombox-writesd --profile Car --descending` |
| Car · MP3 | `boombox-writesd --profile Car --shuffle --dry-run` | `boombox-writesd --profile Car --shuffle` |
| HiRes · FLAC + AAC/MP3 | `boombox-writesd --profile HiRes --ascending --dry-run` | `boombox-writesd --profile HiRes --ascending` |
| Stereo · AAC | `boombox-writesd --profile Stereo --ascending --dry-run` | `boombox-writesd --profile Stereo --ascending` |

`--ascending` はフォルダごとに昇順、`--descending` は降順です。`--shuffle` は全曲に連番を付けて媒体直下に置きます。実行のたびに並びが変わる場合があります。

コピー元、コピー先、曲数、合計容量を確認してください。何も入力せずにReturnを押すと取り消せます。**毎回、表示された媒体名（既定は `SCR-B2`）を入力すると、再確認後に消去が始まります。** 処理が終わるまで媒体やコピー元の内容を変更・移動したり、媒体を抜いたりしないでください。承認後の追加や差し替えを検出したら停止します。途中で中断しても消去済みのデータは戻りません。再生順はお使いのラジカセでも確認してください。

## 収録コマンド

| 作業 | コマンド |
| --- | --- |
| 購入した音源などをライブラリに登録する | `boombox-import-file` |
| 対応する動画の音声をライブラリに登録する | `boombox-import-ytdlp` |
| 曲順・音源形式・演奏時間を確認する | `boombox-tracks` |
| 選択中の1曲の情報を表示する | `boombox-info` |
| ローカルの音源を曲番号付きで書き出す | `boombox-export` |
| 対象曲の再生音を録音する | `boombox-record` |
| 再生機器ごとに設定を保存する | `boombox-config` |
| MP3・AAC・FLAC・ALACを作業フォルダにそろえる | `boombox-convert` |
| 選んだ形式の音源をSDカード・USBメモリーに書き込む | `boombox-writesd` |
| ライブラリの参照とファイルの差異を調べる | `boombox-orphans` |

`--help` で使い方、`--version` で版とビルド元を確認できます。ライブラリの整理はカード作成には不要です。診断結果からゴミ箱に移す操作は、対象を確認し、明示的に承認した場合に限ります。

## 1.4.0 での事前確認と連携

変換前に作業フォルダで `boombox-convert --dry-run` を実行すると、変換・無変換コピー・除外の予定を確認できます。変換後は `converted/` で `boombox-writesd --dry-run` を実行すると、接続した媒体への書き込み予定を確認できます。いずれも音源を新しく保存したり、媒体を消去したりしません。

通常の操作はそのまま使えます。プログラムから呼び出す場合は、各コマンドの `--capabilities` で対応状況を確認してください。対応する操作では `--events` を先頭に指定して進捗と結果をJSONで受け取れます。媒体への書き込みは、このモードでは計画の取得までです。[コマンド連携の仕様と実行例](EVENTS.ja.md)を参照してください。

## 確認できている範囲

1.0.0の開発時にMP3の200曲をSDカードへ書き込み、全件の読み戻しとSCR-B2での再生を確認しました。1.1.1では、仮想exFAT媒体でシャッフル書き込みと読み戻しを検証しました。書き込み対象が0曲の場合は、媒体の既存ファイルを調べず、削除やコピーを始めないことも確認しました。再生できる形式と曲順は機器によって異なります。

1.2.0では合成音源と仮想媒体を使い、録音の中断・再開、変換、書き込み計画と音源の照合を検証しました。実際の録音環境や再生機での動作はこの版では未確認です。

[GitHub Issues](https://github.com/vasco9244/boombox-tools/issues) で正常動作と不具合の両方の報告を歓迎します。機種名、ツールの版、媒体の種類、音声形式・設定と実際の結果をお知らせください。続報も同じIssueへお願いします。個人情報、実音源、生ログを添付しないでください。

## 詳細

- [音源の登録、選曲、書き出し、録音と参照診断](LIBRARY.ja.md)
- [変換対象、保存先、SDカードの消去と書き込み順](SD-CARD.ja.md)
- [必要な権限とデータの扱い](ENVIRONMENT.ja.md)
- [ビルドと検証](BUILD-SPEC.ja.md)、[実機試験](tests/MANUAL.ja.md)、[Homebrewでの配布](distribution/README.ja.md)

## ライセンスと謝辞

Boombox Tools のコードとドキュメントは、[GNU General Public License バージョン3](LICENSE) または利用者が選ぶそれ以降のバージョン（`GPL-3.0-or-later`）の下で利用・改変・再配布できます。

音源の解析・変換・検証を支える [FFmpeg](https://ffmpeg.org/) と、動画情報や音声の取得を支える [yt-dlp](https://github.com/yt-dlp/yt-dlp) の開発者と貢献者の皆さまに感謝します。このツールを使う人が仕組みを学び、改良し、その成果を次の人に渡せるように、GPLを選びました。

両ツールは外部コマンドとして利用しています。[外部ソフトウェアのライセンスと謝辞](THIRD_PARTY_NOTICES.md)もご覧ください。

## 1.4.0 への移行

- CLIの表示は英語です。--language、--set-language、--clear-language を外してください。boombox-config --preferences は選曲者名と設定の有無を示します。不正な機器名はバックアップを取って修正してください。
- boombox-record --test --playlist "Mix" でMusicだけを直接録音します。--direct、--blackhole、--soundsource、--device NAME、--devices は廃止しました。仮想入力は使用しません。
- 書き出し・録音の候補一覧は boombox-tracks --list に統一しました。保存先を末尾に置く例は boombox-export --output ./out --playlist "Mix" に変更してください。--mp3、--aac、--alac、--flac は --format mp3 などに、--reverse と -r は --descending に、-s は --shuffle に置き換えてください。
- 旧出力先 work/ も変換元に含まれます。先に予定を確認してください。再開には所属の分かる記録、一致する初回設定、正規のコンピレーションタグが必要です。照合できない場合は既存ファイルを残し、空の保存先で始めてください。

`SAVED` は今回保存、`VERIFIED` は記録と照合済み、`EXISTING` は同名の未照合出力、`EXCLUDED` は対象外、`FAILED` は失敗、`PENDING` は予定または未着手です。試し録音 `SAMPLE`、中断 `INTERRUPTED`、保存未確認 `UNCONFIRMED` は別に示します。同じ出現は1回だけ数えます。自動処理には構造化された判定コードを使います。

`boombox-config --new Player` と `--edit Player` では最初に無変換のみかを選びます。`y` ではビットレート・周波数・深度の上限とチャンネルの条件が4形式すべてに適用されます。多チャンネルは維持または除外を選びます。`--format mp3 --copy-only` でも条件内のMP3・AAC・ALAC・FLACが対象です。`n` では出力形式、追加の無変換形式、該当するエンコード設定を選びます。保存前に条件を確認してください。`--Player` など無効な名前で停止したときは、設定を退避し既定名も含めて修正してください。
[評価版GUIの翻訳ガイド](TRANSLATING.md)

1.9.1-devの内部試験は[評価版の書き出し手順](evaluation/README.ja.md)を参照してください。
