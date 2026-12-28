[English](CLI-SPEC.md) / [日本語](CLI-SPEC.ja.md)

# Boombox Tools のCLI

## コマンドの契約

全コマンドの `--capabilities` と、6コマンドの先頭オプション `--events` は[連携仕様・操作別対応表](EVENTS.ja.md)と[イベントのSchema](CLI-v2.schema.json)で定義します。指定なしの表示と従来の単一JSONは維持します。

10コマンドの使い方は[README](README.ja.md)にまとめています。`--help` と `--version` はライブラリの操作やSDカードへの書き込みを行いません。版の表示は `コマンド名 版 (40桁のコミットSHA)` です。開発用の `bin/` から実行すると、最後に検証が完了したパッケージの同名のコマンドが起動します。

| コマンド | 入力と動作 |
| --- | --- |
| `boombox-import-file` | 作業フォルダ直下のファイルを調べ、元ファイルを残して登録します。`--dry-run` で対象を確認できます。 |
| `boombox-import-ytdlp` | 対応する動画1件のURLを取ります。`--dry-run` でも登録状況や外部サイトの情報を照会することがあります。 |
| `boombox-tracks` | `--list` でコレクションを表示します。曲一覧の形式は `--format text`、`tsv`、`json` です。 |
| `boombox-info` | 「ミュージック」で選択した1曲を読み取ります。引数は不要です。 |
| `boombox-export` | 対象を選び、コピー可能な音源を曲順に書き出します。`--dry-run` で判定を確認できます。 |
| `boombox-record` | 「ミュージック」の再生音だけを直接録音します。`--dry-run` は判定のみ、`--test` は実際に再生・録音します。 |
| `boombox-config` | 個人用の機器設定を表示・管理します。引数なしで対話します。 |
| `boombox-convert` | M4A（AAC・ALAC）、FLAC、MP3を調べ、指定形式へ変換または無変換で保存します。 |
| `boombox-writesd` | 条件に合う音源を昇順、降順、全曲シャッフルのいずれかでコピーします。対象のカードと計画を照合し、ラベル入力後だけ消去を開始します。 |
| `boombox-orphans` | 保存先の参照を診断します。`--trash` では対話承認後に各項目を再確認し、`--trash --batch` では全体の前後で照合します。後者は途中の登録を移動前に見逃す場合があります。 |

## 出力形式と作業データ

録音処理の停止時は通常表示でも簡潔表示でも、原因、今回の保存番号、失敗・中断の件数、未処理番号、対象外の件数を標準エラーへ表示します。再開時に検証した完成曲は`VERIFIED` として区別し、番号も示します。試し録音は完成曲と区別します。保存状態が未確定なら音源と記録を照合してから再試行します。逐次イベント、TSV、セッションは従来の形式を維持します。

- `convert` の保存先は `./converted/`。無変換コピーも共通です。`Album/work/` と `Album/converted/` は通常の入力で、直下の旧出力は移動・削除しません。
- 変換結果の `INFO` と `SUMMARY` に続き、失敗がなく出力または既存ファイルのスキップがあれば `writesd --dry-run` の例を標準エラーに出します。全件スキップ時は新規保存がない旨も表示します。入力なしと全件除外は終了コード0、失敗は1で、どの場合も実行例を出しません。案内のために媒体へアクセスしません。
- 案内にはプロファイル・形式・無変換・各上限・チャンネル条件を引き継ぎます。新規エンコード専用の `--bitrate` は渡しません。`writesd` で明示した `--max-bitrate` が保存済みの新規MP3用CBR目標より低い場合は、保存済み目標を転送条件から外し、実ファイルに上限を適用します。保存設定は変更しません。明示した目標との矛盾は引き続きエラーです。
- `writesd` は新旧の出力も含めて再帰検索します。通常・`--dry-run` とも設定と媒体を確認し、選曲結果が0件なら集計と理由を標準エラーに表示して終了コード1を返します。媒体の内容走査・容量検査・名前検査・消去確認は1件以上の場合に限ります。消去の承認は通常実行だけです。

- `export` と `record` のオプションは名前より前に指定します。`-h` と `--help` は先頭でヘルプを表示して終了します。保存先は`--output` で指定し、`-h` というフォルダには `./-h`、`--` から始まる相対パスには `./` を付けます。値の欠落、空の保存先、名前の後のオプション、`--output -h` は引数エラーで終了コード2です。
- `record --test` は範囲内の先頭対象1曲を約10秒録音します。`--limit 1`、`--seconds 10` は併用可能です。異なる数値は順序を問わず終了コード2です。複数曲の試聴には `--seconds N --limit M` を使います。
- `record` は検証済み音源を保存し、変更した設定の復元を試みてから完了を表示します。復元が失敗した場合は項目を示して非0で終了し、先に発生したエラーや中断の終了コードを保ちます。`info` は一部の取得に失敗しても取得済みの値を表示し、取得失敗や応答欠落を非0で知らせます。
- `convert` は入力ルート直下を作業場所に使うため、`converted/` に書き込める場合も入力ルートの書き込み・検索権限が必要です。`--dry-run` も同じ権限を検査します。権限不足は workspace.permission、一時領域作成失敗は workspace.create で終了1です。
- `convert` は出力先のフォルダが読み取り専用でも、保存名が競合しない既存の通常ファイルを保持してスキップします。保存名の競合、リンク、ディレクトリ、新規保存の失敗、FLACの宣言と復号サンプル数の不一致は該当曲のエラーです。他の曲を続行し、失敗があれば集計後に終了コード1を返します。
- `convert` は直下の `converted/`（大小文字不問）、隠し項目とリンクを除いて再帰し、`converted/` 以下に元の階層と名前で変換先と許可した形式を保存します。無変換時はファイル全体の同一性を確認し、ピーク超過は `WARN` のみで成功に数えます。入力のパケット欠落、分割M4Aを含む音声データの宣言サイズと実ファイルの矛盾、サンプル数の不一致、復号不能を検出した曲は保存せず、他の曲を続けて終了コード1を返します。検出の範囲は[変換手順](SD-CARD.ja.md#変換中の入力の確認)を参照してください。`writesd` は再変換しません。
- `convert` は新規エンコードの検査ごとに曲名を含む相対パス、試行回数、復号ピーク、超過数と全チャンネルの合計サンプル数、元音源からの累積減衰量を標準エラーに出します。検査不能または4回目にも超過があれば、その曲は未保存のまま失敗に数えます。
- `convert` は1曲分の一時コピーを使い、再試行前と保存前に入力の実体と内容を照合します。変更や確認不能の場合も、その曲の出力を残さず理由を標準エラーに出し、他の曲を続けて集計後に終了コード1を返します。

- [ライブラリ操作](LIBRARY.ja.md)、[プレイリスト](PLAYLIST-SPEC.ja.md)、[参照診断と整理](ORPHANS-SPEC.ja.md)、[変換とカードの作成](SD-CARD.ja.md)に手順と例外を記載しています。
- `boombox-tracks --format json` で出力する曲一覧では、`command` の値は `boombox-tracks` です。
- [JSON Schema](CLI-v1.schema.json) はコマンド名ごとにデータの形式を定義しています。スキーマにはCLIが出力しない形式も含みます。JSON出力の可否や対話操作の要否は各コマンドの `--help` で確認してください。
- 録音の再開情報や登録済みの曲の識別子の扱い、診断ログの保存先は[実行環境](ENVIRONMENT.ja.md)を参照してください。

## 個人設定

`boombox-config --path` は保存先、`--list` は一覧、`--show [名前]` は設定を表示します。初回の保存まで作成しません。`--new 名前` と `--edit 名前` は対話後に保存を確認します。最初の作成時に標準となり、`--use 名前` で切り替えます。`--delete 名前` は確認後に削除します。`--reset` は RESET で全設定を初期化します。破損時は内容を別途退避してから対処してください。

`--export ファイル` はJSON全体を新規保存し、`--import ファイル` は同名を拒否して追加します。書き出しには個人設定が含まれるため取り扱いに注意します。取り込み時は受け手の選曲者名を維持し、媒体の識別情報を外し、`--register 名前` で改めて実物を照合します。表示内容を確認して REGISTER を入力すると volume_uuid と取得できた disk_uuid を保存します。消去の承認は書き込みごとに別に必要です。

```json
{"schema_version":1,"default_profile":"HiRes","profiles":{"HiRes":{"format":"flac","passthrough":["aac","mp3"],"max_sample_rate":96000,"max_bit_depth":24,"volume":"MUSIC","order":"ascending","layout":"preserve"}}}
```

プロファイル名の先頭に `--` は使えません。保存済みの名前に該当するものがあると、`boombox-config --list` と `--show` は `config.name` で停止します（終了コード1）。設定ファイルは変更されません。`config.json` をバックアップし、`profiles` 内の名前を修正してください。`default_profile` がその名前を参照していれば、同じ名前に直してから再実行します。

`boombox-config --events --resolve --for convert` または `--for writesd` の後に今回の条件を付けると、それぞれの実行時と同じ規則で検査します。対象の省略時や進捗・停止・保存先の判定範囲は[連携仕様](EVENTS.ja.md)を参照してください。

保存先は絶対パスの XDG_CONFIG_HOME（既定 ~/.config）の下の boombox-tools/config.json です。UTF-8、1 MiB以下。default_profile は未選択なら空文字。プロファイルの項目は次のとおりです。

| キー | 値・対応する指定 |
| --- | --- |
| format | `--format mp3`（既定）、`--format aac`、`--format alac`、`--format flac` から1回だけ指定 |
| passthrough | 追加で無変換を許す形式の配列。既定は空。`--passthrough aac,mp3`、解除は none |
| copy_only | 真偽値、既定 false。`--copy-only` は全対応形式を対象に上限内だけコピー。ステレオ化や新規符号化設定と併用不可 |
| quality / bitrate | 新規MP3は V0 または `--bitrate` でCBR（32/40/48/56/64/80/96/112/128/160/192/224/256/320 kbps）。新規AACは目標256 kbps |
| max_bitrate | `--max-bitrate` MP3・AACの無変換と変換後の転送上限、8〜9999 kbps |
| max_sample_rate / max_bit_depth | `--max-sample-rate` 8000〜384000 Hz、`--max-bit-depth` 16/24/32 bit。未指定は上限なし |
| channels | `--channels` 多チャンネルの維持 preserve（既定）、2ch化 stereo、除外 exclude |
| volume | `--volume` ラベル。既定 SCR-B2 |
| order / layout | ascending・descending は preserve、shuffle は flat。既定は昇順・階層維持 |

convert と writesd は組込値、標準または `--profile 名前`、今回の指定の順に適用し、個人設定へ書き戻しません。媒体と順序は writesd 専用です。`--dry-run` は convert の保存前判定にも使えます。無変換の上限を超えた曲は許された変換だけを試みます。設定不正・矛盾・未登録媒体のまま代替設定へ切り替えません。

新規MP3のCBR目標が上限を超える場合や、AACを作る設定で上限が256 kbps未満の場合は保存・取り込み・実行時に config.invalid で停止します。目標だけを指定しても既存音源の上限にはなりません。既存AACでビットレートを確認できないか上限を超え、AACを指定した場合は audio.bitrate で除外します。変換結果は保存前に writesd と同じ条件で実ファイルを照合します。転送不可の場合は変換失敗です。

媒体の割当単位は diskutil の VolumeAllocationBlockSize を使用します。取得不能・容量不足は media.capacity。消去の再照合と部分完了の表示は[媒体の手順](SD-CARD.ja.md)に従います。

## 表紙と処理判定

export の一時コピーと record のALAC確定前に表紙を確認します。JPEGを再圧縮せず、PNG・WebPは白背景のJPEGにし、欠落時は同じ曲のライブラリ画像、続いて永続IDでミュージックの画像を参照します。裏表紙を代用しません。画像取得や安全な格納ができない場合は曲を特定して警告し、元の音声と画像で続行します。作業音源の同一性を失った場合は audio.changed でその曲の確定を拒否します。既存出力は変更しないため、新しい保存先で再実行してください。

内部の設定・判定は表示文から独立しています。設定違反は config.invalid、媒体の相違は media.changed で停止。音声の判定は copy / encode / exclude と入力形式、出力形式、Hz・チャンネル数・bit、理由（audio.compatible、audio.rate、audio.depth、audio.channels、audio.bitrate、convert.lossy_to_lossless、convert.mp3_to_aac など）を渡します。意図した除外は失敗に含めません。無音は数値欄で -inf と表し、表示語を解析しません。artwork.added / artwork.jpeg は補完・変換、artwork.unavailable 等は音声保存を妨げない警告です。逐次出力では無音のピークを null とします。

## 表示とプレイリスト設定

```bash
boombox-config --preferences
boombox-config --playlist-album-artist "DJ Mix"
boombox-tracks --playlist "Mix"
boombox-config --clear-playlist-album-artist
```

CLIの表示は英語です。曲名、パス、機器名などの原文は維持します。許可画面の言語はmacOSが選びます。`--quiet` は進捗を簡略化し、`--verbose` は明細を増やします。どちらも操作の前に置きます。警告・失敗・確認は省略しません。`--preferences` は `playlist_album_artist` と `artist_configured` を示します。旧 `language` キーは無視し、読み取り時はファイルを変更せず次の設定保存時に取り除きます。

`boombox-config` の artist で、初回はMacのフルネームを候補に表示します。使いたい名前を入力して y で確定するまで採用しません。別名を使えます。`playlist_album_artist` を設定しない場合は `Various Artists` です。音源のタグは他の人にも見えます。設定操作は1回に1つ指定します。

### プレイリストを1枚のアルバムにする

```bash
boombox-config --playlist-album-artist "DJ Mix"
boombox-export --playlist "Mix"
boombox-record --playlist "Mix"
```

同じ新規作業フォルダで実行します。録音から始めても構いません。アルバム名はプレイリスト名、アルバムアーティストは選曲者（未設定なら `Various Artists`）。コンピレーションを有効にし、ディスク1/1、トラックは元の位置/総曲数にします。曲ごとのアーティスト、曲名、表紙を残します。選曲・再生範囲が変わった場合は新しい保存先を使ってください。同じ作業では初回に確定した名前を使います。原本は変更せず、タグのために再エンコードしません。M3U8は自動作成・更新せず、既存ファイルにも触れません。[詳細](PLAYLIST-SPEC.ja.md)を参照してください。

## 曲ごとの詳細表示

通常の曲一覧、書き出し、録音では、先頭の共通指定に `--verbose` を付けると、出現位置別の曲IDと判定や再生範囲を標準エラーにも表示します。個人の曲IDを含むため公開しないでください。TSV・JSON・イベントには混ぜません。

## 処理結果と設定

`SAVED` は今回保存、`VERIFIED` は記録と照合済み、`EXISTING` は同名の未照合出力、`EXCLUDED` は対象外、`FAILED` は失敗、`PENDING` は予定または未着手です。試し録音 `SAMPLE`、中断 `INTERRUPTED`、保存未確認 `UNCONFIRMED` は別に示します。同じ出現は1回だけ数えます。自動処理には構造化された判定コードを使います。

`boombox-config --new Player` と `--edit Player` では最初に無変換のみかを選びます。`y` ではビットレート・周波数・深度の上限とチャンネルの条件が4形式すべてに適用されます。多チャンネルは維持または除外を選びます。`--format mp3 --copy-only` でも条件内のMP3・AAC・ALAC・FLACが対象です。`n` では出力形式、追加の無変換形式、該当するエンコード設定を選びます。保存前に条件を確認してください。`--Player` など無効な名前で停止したときは、設定を退避し既定名も含めて修正してください。
