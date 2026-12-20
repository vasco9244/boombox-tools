# Boombox Tools

**Macの「ミュージック」から、ラジカセで聴くためのSDカードを作るコマンド集です。**

音楽配信ストアで購入した曲や、手持ちのCDから取り込んだ曲を「ミュージック」でまとめて管理します。聴きたいアルバムやプレイリストを選ぶと、Boombox Toolsで曲順を保ったまま書き出し、MP3に変換してカードに収められます。複数のアルバムを混ぜて聴くときは、書き込み時に全曲をシャッフルできます。

CDの取り込みや曲情報、プレイリストの編集には「ミュージック」を使います。取り込み、録音、複製が認められた音源をお使いください。

## はじめに

開発版 `1.1.0` には、音源の登録からSDカードへの書き込みまでを扱う[10コマンド](#収録コマンド)が含まれます。Apple Silicon搭載MacとmacOS 27以降が対象です。

[必要なソフトウェアと権限](ENVIRONMENT.md)を確認してください。

表紙の処理にはmacOSの標準機能を使用します。FFmpeg、yt-dlpはHomebrewが依存関係として導入します。公開中の1.0.1には、以下の設定・ロスレス出力・複数形式の書き込みは含まれません。開発版の試用は「ソースから試す」を参照してください。

Homebrewは、Macでソフトウェアのインストールや更新に使うツールです。初めて使う方は、[Homebrewの公式サイト](https://brew.sh/ja/)の手順に沿ってインストールし、最後に表示される案内に従って初期設定を済ませてください。

ターミナルで `brew --version` を実行し、バージョンが表示されれば準備完了です。

### Homebrewでインストールする

公開リポジトリの `Formula/boombox-tools.rb` を確認し、このFormulaを信頼する場合に実行してください。配布用のFormulaが掲載されてから利用できます。ソースと同じリポジトリを使うため、初回はGitのURLも指定します。

```sh
brew tap vasco9244/boombox-tools https://github.com/vasco9244/boombox-tools.git
brew trust --formula vasco9244/boombox-tools/boombox-tools
brew install vasco9244/boombox-tools/boombox-tools
brew test vasco9244/boombox-tools/boombox-tools
```

10コマンドをまとめて導入します。FFmpegとyt-dlpはHomebrewが依存関係として管理します。更新や削除の前にすべてのコマンドを終了してください。更新には `brew update` と `brew upgrade vasco9244/boombox-tools/boombox-tools`、削除には `brew uninstall vasco9244/boombox-tools/boombox-tools` を使います。

### ソースから試す

[ビルド手順](BUILD-SPEC.md)を終えた後、リポジトリのルートで次のコマンドを実行します。開いているターミナルでビルドしたコマンドを使えます。

```sh
export PATH="$PWD/build/dev-current/bin:$PATH"
boombox-tracks --version
```

## プレイリストから1枚作る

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

例えば `001 曲名.m4a` から `work/001 曲名.mp3` ができます。サブフォルダの構成と曲番号は維持します。元の音源や既存のMP3は上書きしません。

元からMP3の曲は **そのままファイルごとコピー** します。新しくエンコードする曲は保存前に最後まで復号します。ピークが0 dBFSを超えた曲だけ、元音源から音量を下げて変換し直します。補正量と超過数は曲ごとに表示します。録音済みのALACはそのまま使えます。[検査の範囲と失敗時の扱い](SD-CARD.md#ピーク検査)も確認してください。

変換中は元音源の編集や差し替えを避けてください。処理中の1曲分の一時コピーを作り、元音源の変更を検出した曲は保存せずに次へ進みます。元音源を確認してから再実行すると、完成済みのMP3はそのまま残ります。

同じ場所に `曲.m4a` と `曲.flac` がある場合など、保存名が衝突する曲は変換できません。エラーに表示された入力を確認してください。出力位置にフォルダやリンクがある場合も成功扱いにしません。

読み取り専用のフォルダに既存のMP3があればそのまま残します。変換・無変換コピーのどちらでも、入力に記録された音声の総数やデータサイズから欠落を検出した曲は保存しません。保存できなかった曲は失敗に数え、他の曲の処理を続けます。カードへ書き込む前に、最後の集計で失敗がないか確認してください。

録音する曲がある場合は、変換前に同じ作業フォルダで[試し録音と全長録音](LIBRARY.md#再生音を録音する)を行います。録音時は曲ごとにピークを確認し、24bitに収まらない曲だけ全チャンネルを一緒に減衰させます。すでに音が割れたファイルの修復はできません。

### 録音も加える場合

変換の前に、同じ作業フォルダで次の順に実行します。書き出しと録音は逆順でも使えます。

```sh
boombox-export --playlist "ラジカセ用"
boombox-record --dry-run --playlist "ラジカセ用"
boombox-record --playlist "ラジカセ用"
boombox-convert
```

**書き出しと録音の間でフォルダを空にしないでください。** 共通のM3U8に完成分が曲順で集まります。中断したときはセッションJSON、完了記録、完成曲と作業データを残し、表示されたセッションJSONを `boombox-record --resume` に渡します。

書き出し・録音時に表紙がなければ、同じ曲の「ミュージック」の画像を探します。JPEGは再圧縮せず、PNG・WebPは白背景のJPEGにします。画像だけの失敗は警告し、音声と元の画像を保ちます。以前の出力の無変換コピーには画像を追加しません。補完し直す場合は、新しい空フォルダで書き出し・録音からやり直します。

### AACで保存したいとき

同じ作業フォルダで `boombox-convert --aac` を実行すると、ALACとFLACからAAC-LC（目標256 kbps）を作ります。すでにAACのM4Aなら、ビットレートを変えずにファイルごとコピーします。MP3の入力はこのモードでは対象外です。`work/001 曲名.m4a` と `work/001 曲名.mp3` は共存できます。書き込み時にも同じ形式を指定してください。

どちらのモードでも無変換コピーではタグ・ジャケットも含めて元の内容を保ちます。復号ピークが0 dBFSを超えても警告だけで、音量は変えません。WAV・AIFFは対象外です。[形式別の処理と注意点](SD-CARD.md)を参照してください。

### 機器に合わせる

設定がない場合はMP3 VBR V0、媒体名 `SCR-B2`、昇順・階層維持です。例として、FLAC対応機でAAC・MP3もそのまま聴く場合は次のようにします。

```sh
boombox-convert --flac --passthrough aac,mp3
(cd work && boombox-writesd --volume MUSIC --flac --passthrough aac,mp3 --dry-run)
```

AAC・MP3をFLAC・ALACへ変換することはできません。無変換の条件に合わず変換も許されない曲は除外されます。意図した除外と、破損や保存失敗を区別して集計を確認します。作り直しは利用者が管理します。最初からの場合は新しい空フォルダを用意し、変換だけの場合は必要なファイルを退避して `work/` を整理してください。自動クリアはありません。変換も書き込みも実ファイルを直接調べます。前工程の履歴は不要で、前回分や中断時のファイルも条件に合えば含まれます。

繰り返し使うときは `boombox-config --new HiRes` で設定を作り、形式を `flac`、無変換を `aac,mp3`、媒体名を `MUSIC` にします。機器の説明書に合わせて上限を指定します。`HiRes` は設定の名前です。

```sh
boombox-config --show HiRes
boombox-config --register HiRes
boombox-convert --profile HiRes
(cd work && boombox-writesd --profile HiRes --dry-run)
```

`boombox-config --path` で保存先を確認できます。初回保存時に `~/.config/boombox-tools/config.json` を作ります。絶対パスの `XDG_CONFIG_HOME` があればその下の `boombox-tools/config.json` を使います。更新・削除・再導入でも設定は残ります。初期化は `boombox-config --reset` で確認後に行います。移行には[設定の書き出しと取り込み](CLI-SPEC.md#個人設定)を使い、媒体は再確認してください。

### 3. SDカードに書き込む

**消去を承認するとカード上の利用者データが隠し項目も含めて削除されます。** 必要なデータを退避し、専用のカードを用意してください。未設定なら書き込み先は `/Volumes/SCR-B2` です。先に `boombox-writesd --dry-run` で曲順と消去範囲を確認してください。

先ほど表示された作業フォルダの `work` をターミナルで開き、以下のどれか1つを実行します。すでにMP3がそろっていれば、そのフォルダから始められます。

| 聴きたい順序 | 実行するコマンド | カード上の配置 |
| --- | --- | --- |
| 曲番号順 | `boombox-writesd` | フォルダごとに名前の昇順 |
| 逆順 | `boombox-writesd --descending` | フォルダごとに名前の降順 |
| 全曲シャッフル | `boombox-writesd --shuffle` | 全フォルダの曲に連番を付けてカード直下に集約 |

コピー元、コピー先、曲数、合計容量を確認してください。何も入力せずにReturnを押すと取り消せます。**毎回、表示された媒体名（既定は `SCR-B2`）を入力して確定すると消去が始まります。** 途中で中断しても消去済みのデータは戻りません。再生順はお使いのラジカセでも確認してください。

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
| 選んだ形式の音源をSDカードに書き込む | `boombox-writesd` |
| ライブラリの参照とファイルの差異を調べる | `boombox-orphans` |

`--help` で使い方、`--version` で版とビルド元を確認できます。ライブラリの整理はカード作成には不要です。診断結果からゴミ箱に移す操作は、対象を確認し、明示的に承認した場合に限ります。

## 確認できている範囲

1.0.0の開発時にMP3の200曲をSDカードへ書き込み、全件の読み戻しとSCR-B2での再生を確認しました。1.1.0での合成音源の変換試験や仮想exFAT媒体の試験は、実際のSDカード・USBメモリーへの書き込みや各機種での再生と分けて扱います。すべての機器での再生や順序は保証できません。

[GitHub Issues](https://github.com/vasco9244/boombox-tools/issues) で正常動作と不具合の両方の報告を歓迎します。機種名、ツールの版、媒体の種類、音声形式・設定と実際の結果をお知らせください。個人情報や音源の添付は不要です。

## 詳細

- [音源の登録、選曲、書き出し、録音と参照診断](LIBRARY.md)
- [変換対象、保存先、SDカードの消去と書き込み順](SD-CARD.md)
- [必要な権限とデータの扱い](ENVIRONMENT.md)
- [ビルドと検証](BUILD-SPEC.md)、[実機試験](tests/MANUAL.md)、[Homebrewでの配布](distribution/README.md)

## ライセンスと謝辞

Boombox Tools のコードとドキュメントは、[GNU General Public License バージョン3](LICENSE) または利用者が選ぶそれ以降のバージョン（`GPL-3.0-or-later`）の下で利用・改変・再配布できます。

音源の解析・変換・検証を支える [FFmpeg](https://ffmpeg.org/) と、動画情報や音声の取得を支える [yt-dlp](https://github.com/yt-dlp/yt-dlp) の開発者と貢献者の皆さまに感謝します。このツールを使う人が仕組みを学び、改良し、その成果を次の人に渡せるように、GPLを選びました。

両ツールは外部コマンドとして利用しています。[外部ソフトウェアのライセンスと謝辞](THIRD_PARTY_NOTICES.md)もご覧ください。
