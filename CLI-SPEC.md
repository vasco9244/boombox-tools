# Boombox Tools のCLI

## コマンドの契約

10コマンドの使い方は[README](README.md)にまとめています。`--help` と `--version` はライブラリの操作やSDカードへの書き込みを行いません。版の表示は `コマンド名 版 (40桁のコミットSHA)` です。開発用の `bin/` から実行すると、最後に検証が完了したパッケージの同名のコマンドが起動します。

| コマンド | 入力と動作 |
| --- | --- |
| `boombox-import-file` | 作業フォルダ直下のファイルを調べ、元ファイルを残して登録します。`--dry-run` で対象を確認できます。 |
| `boombox-import-ytdlp` | 対応する動画1件のURLを取ります。`--dry-run` でも登録状況や外部サイトの情報を照会することがあります。 |
| `boombox-tracks` | `--list` でコレクションを表示します。曲一覧の形式は `--format text`、`tsv`、`json` です。 |
| `boombox-info` | 「ミュージック」で選択した1曲を読み取ります。引数は不要です。 |
| `boombox-export` | 対象を選び、コピー可能な音源を曲順に書き出します。`--dry-run` で判定を確認できます。 |
| `boombox-record` | 録音対象の曲を再生し、音声を取り込みます。`--dry-run` は判定のみ、`--test` は実際に再生・録音します。 |
| `boombox-config` | 個人用の機器設定を表示・管理します。引数なしで対話します。 |
| `boombox-convert` | M4A（AAC・ALAC）、FLAC、MP3を調べ、指定形式へ変換または無変換で保存します。 |
| `boombox-writesd` | 条件に合う音源を昇順、降順、全曲シャッフルのいずれかでコピーします。対象のカードと計画を照合し、ラベル入力後だけ消去を開始します。 |
| `boombox-orphans` | 保存先の参照を診断します。`--trash` では対話承認後に各項目を再確認し、`--trash --batch` では全体の前後で照合します。後者は途中の登録を移動前に見逃す場合があります。 |

## 出力形式と作業データ

- `export` と `record` のオプションは名前より前に指定します。`-h` と `--help` は先頭でヘルプを表示して終了します。保存先は末尾か `--output` の片方だけに指定し、`-h` というフォルダには `./-h`、`--` から始まる相対パスには `./` を付けます。値の欠落、空の保存先、名前の後のオプション、`--output -h` は引数エラーで終了コード2です。
- `record --test` は範囲内の先頭対象1曲を約10秒録音します。`--limit 1`、`--seconds 10` は併用可能です。異なる数値は順序を問わず終了コード2です。複数曲の試聴には `--seconds N --limit M` を使います。
- `record` は検証済み音源を保存し、変更した設定の復元を試みてから完了を表示します。復元が失敗した場合は項目を示して非0で終了し、先に発生したエラーや中断の終了コードを保ちます。`info` は一部の取得に失敗しても取得済みの値を表示し、取得失敗や応答欠落を非0で知らせます。
- `convert` は読み取り専用のフォルダでも、保存名が競合しない既存の通常ファイルを保持してスキップします。保存名の競合、リンク、ディレクトリ、新規保存の失敗、FLACの宣言と復号サンプル数の不一致は該当曲のエラーです。他の曲を続行し、失敗があれば集計後に終了コード1を返します。
- `convert` は直下の `work/`、隠し項目とリンクを除いて再帰し、`work/` 以下に元の階層と名前で変換先と許可した形式を保存します。無変換時はファイル全体の同一性を確認し、ピーク超過は `WARN` のみで成功に数えます。入力のパケット欠落、分割M4Aを含む音声データの宣言サイズと実ファイルの矛盾、サンプル数の不一致、復号不能を検出した曲は保存せず、他の曲を続けて終了コード1を返します。検出の範囲は[変換手順](SD-CARD.md#変換中の入力の確認)を参照してください。`writesd` は再変換しません。
- `convert` は新規エンコードの検査ごとに曲名を含む相対パス、試行回数、復号ピーク、超過数と全チャンネルの合計サンプル数、元音源からの累積減衰量を標準エラーに出します。検査不能または4回目にも超過があれば、その曲は未保存のまま失敗に数えます。
- `convert` は1曲分の一時コピーを使い、再試行前と保存前に入力の実体と内容を照合します。変更や確認不能の場合も、その曲の出力を残さず理由を標準エラーに出し、他の曲を続けて集計後に終了コード1を返します。

- [ライブラリ操作](LIBRARY.md)、[プレイリスト](PLAYLIST-SPEC.md)、[参照診断と整理](ORPHANS-SPEC.md)、[変換とカードの作成](SD-CARD.md)に手順と例外を記載しています。
- `boombox-tracks --format json` で出力する曲一覧では、`command` の値は `boombox-tracks` です。
- [JSON Schema](CLI-v1.schema.json) はコマンド名ごとにデータの形式を定義しています。スキーマにはCLIが出力しない形式も含みます。JSON出力の可否や対話操作の要否は各コマンドの `--help` で確認してください。
- 録音の再開情報や登録済みの曲の識別子の扱い、診断ログの保存先は[実行環境](ENVIRONMENT.md)を参照してください。

## 個人設定

`boombox-config --path` は保存先、`--list` は一覧、`--show [名前]` は設定を表示します。初回の保存まで作成しません。`--new 名前` と `--edit 名前` は対話後に保存を確認します。最初の作成時に標準となり、`--use 名前` で切り替えます。`--delete 名前` は確認後に削除します。`--reset` は RESET で全設定を初期化します。破損時は内容を別途退避してから対処してください。

`--export ファイル` はJSON全体を新規保存し、`--import ファイル` は同名を拒否して追加します。移行時は媒体の識別情報を外し、`--register 名前` で改めて実物を照合します。表示内容を確認して REGISTER を入力すると volume_uuid と取得できた disk_uuid を保存します。消去の承認は書き込みごとに別に必要です。

```json
{"schema_version":1,"default_profile":"HiRes","profiles":{"HiRes":{"format":"flac","passthrough":["aac","mp3"],"max_sample_rate":96000,"max_bit_depth":24,"volume":"MUSIC","order":"ascending","layout":"preserve"}}}
```

保存先は絶対パスの XDG_CONFIG_HOME（既定 ~/.config）の下の boombox-tools/config.json です。UTF-8、1 MiB以下。default_profile は未選択なら空文字。プロファイルの項目は次のとおりです。

| キー | 値・対応する指定 |
| --- | --- |
| format | `--format mp3`（既定）、aac、alac、flac。短縮形 `--mp3`・`--aac`・`--alac`・`--flac` も含め形式指定は1回 |
| passthrough | 追加で無変換を許す形式の配列。既定は空。`--passthrough aac,mp3`、解除は none |
| copy_only | 真偽値、既定 false。`--copy-only` は全対応形式を対象に上限内だけコピー。ステレオ化や新規符号化設定と併用不可 |
| quality / bitrate | 新規MP3は V0 または `--bitrate` でCBR（32/40/48/56/64/80/96/112/128/160/192/224/256/320 kbps）。新規AACは目標256 kbps |
| max_bitrate | `--max-bitrate` MP3・AACの無変換と変換後の転送上限、8〜9999 kbps |
| max_sample_rate / max_bit_depth | `--max-sample-rate` 8000〜384000 Hz、`--max-bit-depth` 16/24/32 bit。未指定は上限なし |
| channels | `--channels` 多チャンネルの維持 preserve（既定）、2ch化 stereo、除外 exclude |
| volume | `--volume` ラベル。既定 SCR-B2 |
| order / layout | ascending・descending は preserve、shuffle は flat。既定は昇順・階層維持 |

convert と writesd は組込値、標準または `--profile 名前`、今回の指定の順に適用し、個人設定へ書き戻しません。媒体と順序・`--dry-run` は writesd 専用です。無変換の上限を超えた曲は許された変換だけを試みます。設定不正・矛盾・未登録媒体のまま代替設定へ切り替えません。

新規MP3のCBR目標が上限を超える場合や、AACを作る設定で上限が256 kbps未満の場合は保存・取り込み・実行時に config.invalid で停止します。目標だけを指定しても既存音源の上限にはなりません。既存AACでビットレートを確認できないか上限を超え、AACを指定した場合は audio.bitrate で除外します。変換結果は保存前に writesd と同じ条件で実ファイルを照合します。転送不可の場合は変換失敗です。

媒体の割当単位は diskutil の VolumeAllocationBlockSize を使用します。取得不能・容量不足は media.capacity。消去の再照合と部分完了の表示は[媒体の手順](SD-CARD.md)に従います。

## 表紙と処理判定

export の一時コピーと record のALAC確定前に表紙を確認します。JPEGを再圧縮せず、PNG・WebPは白背景のJPEGにし、欠落時は同じ曲のライブラリ画像、続いて永続IDでミュージックの画像を参照します。裏表紙を代用しません。画像取得や安全な格納ができない場合は曲を特定して警告し、元の音声と画像で続行します。作業音源の同一性を失った場合は audio.changed でその曲の確定を拒否します。既存出力は変更しないため、新しい保存先で再実行してください。

内部の設定・判定は表示文から独立しています。設定違反は config.invalid、媒体の相違は media.changed で停止。音声の判定は copy / encode / exclude と入力形式、出力形式、Hz・チャンネル数・bit、理由（audio.compatible、audio.rate、audio.depth、audio.channels、audio.bitrate、convert.lossy_to_lossless、convert.mp3_to_aac など）を渡します。意図した除外は失敗に含めません。無音は数値欄で -inf と表し、表示語を解析しません。artwork.added / artwork.jpeg は補完・変換、artwork.unavailable 等は音声保存を妨げない警告です。これらは公開JSONモードを追加するものではありません。
