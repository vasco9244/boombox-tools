# Boombox Tools 1.9.1-dev 内部評価版

[English](README.md) ・ [旧版の資料](README-190.ja.md)

1.9.1-dev以降の試験は[試験範囲の選択](../tests/MANUAL.ja.md#試験範囲の選択)に従います。以下は各試験の実行方法です。公開版1.4.0の実機手順とは区別します。

Apple Silicon搭載Mac、macOS 27.3.1以降で試します。公開版1.4.0とは環境を分けてください。GUIは同梱CLIのconfig、import、tracks、prepare、write、orphansを使います。CLIは英語で表示します。[#79](https://github.com/vasco9244/boombox-tools/issues/79) と [#80](https://github.com/vasco9244/boombox-tools/issues/80) が今回の仕様です。

## 最初の操作と書き出し

初回に書き込めるフォルダを選びます。取消後は次回も初回設定から始まります。機器はこのときか、後で設定画面から作れます。言語、録音先、既定フォルダも設定画面で変更できます。ミュージックへの取り込み、または選曲から始め、曲を確定して「メディアに書き出し」へ進みます。もう一度アプリを開くと元のウインドウに戻ります。必要な録音は書き出しの中で確認します。CLIのprepareは引き続き単独で使えます。

チェックを変更すると、同梱CLIが選択した位置の曲数、演奏時間、録音予定を再確認します。すべてのチェックを外すと全曲が対象です。中断したら結果欄の案内と処理済み件数を確認してください。表示言語を切り替えても処理は再実行されません。元の理由コードと英語の説明は技術情報から確認できます。

評価版のCLIまたはアプリに同梱したCLIの絶対パスを使い、以下のパスと選曲名は試験用のものに置き換えます。

```sh
boombox config output "/Volumes/Test/Player"
boombox config show
boombox config profile Portable mp3,aac aac album ascending
boombox config profile Lossless flac - artist descending
boombox config default Portable
boombox write Mix --dry-run
boombox write Mix
boombox write Mix --output "/Volumes/Test/Another"
```

MP3・AAC・ALAC・FLACから機器で再生できる形式を選びます。1形式なら変換先は自動で決まり、複数ならその中から1つ選びます。対応形式はタグが変わっても再圧縮しません。旧上限や品質指定は使いません。配置はアルバム別、アーティスト別、集約から選べます。順序は昇順・降順・全曲シャッフルで、シャッフルは集約します。同じ順で再現する場合は計画のseedを--seedで指定します。

空の出力先には消去確認なしで書き出します。後からファイルが現れても消去権限はありません。空でなければフルパスを確認し、**add（追加）・empty（空にして書き出す）・cancel（中止）** を一度だけ選びます。**empty は、承認後に追加・変更された項目、不可視ファイル、サブフォルダを含め、消去時の中身をすべて削除します。復元できません。** 追加は照合済みの曲を再利用し、競合時は上書きせず停止します。取消、承認入力の終了、録音・準備の失敗では消去しません。録音開始には別の承認が必要です。

CLIの設定領域のsettings.jsonを使います。機器未設定でも出力先だけ登録できます。設定時には書き出しません。--outputは今回限りです。原本・キャッシュ・設定・作業先と重なる出力先は使えません。移行操作は不要です。保存時に旧設定と特定できたconfig.jsonだけを整理します。照会・プレビューでは整理しません。識別不能なファイルは残し、接続先の一時切断にも注意してください。

入力の `.DS_Store` は完全一致の予約名です。内容を問わず選曲から外します。`.DS_Store.mp3` や大小文字違いは対象に残します。`._` で始まるファイルは AppleDouble の構造を確認できた場合だけ除外します。出力先の消去では種別を問いません。フォルダ自体、親・兄弟、外部リンク先や他マウントは対象外です。システム管理領域や原本等と重なる場合は専用のサブフォルダを選んでください。NAS、SD、USBも共通です。フォーマットしません。対象の交換・切断時は実績を確認して再計画してください。消去完了後に再生成された補助ファイルはそのまま残します。

[書き出し計画のJSON仕様](write-plan.schema.json) は `--dry-run --format json` とイベントで共通です。`--plan-id ID` で今回のプレビューと同じ出力先実体・選曲・設定に限定できます。IDは許可ではありません。`--events --approval-events` では、`choice_required` が真のときだけ `choice` に `add` または `empty`、録音時は別の `record` に `yes` を同じプロセスへ返します。各行は `run_id`・`request_id`・`kind`・`answer` を持つJSONです。拒否時は `cancel`。`deleted`・`deleted_paths` は実際の削除、`written`・`verified`・`unconfirmed` は曲の実績です。

回帰試験は合成専用CLIと未作成の絶対パスで `bash tests/evaluation-erase.sh "$CLI" "$NEW_DIR"` を実行します。新規の仮想exFATで試す場合はその中の未作成サブフォルダを第3引数に追加し、ログはMacに保管します。回答前と回答後の更新日時を保った変更、新計画、中断、無変更の対照を確認します。

通常と新規仮想exFATで `bash tests/evaluation-erase.sh "$CLI" "$LOG" "$DEST"` を実行し、回答前・回答後の変更は継続、出力先の交換は拒否、中断時は実績を確認します。

`bash tests/evaluation-appledouble.sh "$CLI" "$NEW_DIR"` で追加・取消と一括消去を比較します。合成Mixを含む隔離環境で `bash tests/evaluation-scope.sh "$CLI" "$LOG" "$DEST" "$FINDER_SAMPLE" "$SIDECAR"` を実行し、空・非空、EOF、消去後の再生成、兄弟ファイルの保持を確認します。各試験に新規の絶対パスを使ってください。

[ランチャー手順](../tests/launcher/README.md)を参照してください。専用の依存ツールを使い、tests/evaluation-folders.shには合成版CLI、tests/gui.shには合成版アプリ、tests/evaluation-cask.shには通常・合成の各ビルドディレクトリを渡し、最後に新しい記録先を指定します。すべて絶対パスです。旧版資料の媒体登録、品質指定、設定移行、独立した録音準備画面の試験は1.9.0専用です。

`bash tests/evaluation-managed.sh "$CLI" "$NEW_DIR" "$NEW_OUTPUT" "$FINDER_SAMPLE"` で合成曲とFinderが生成した試験用 `.DS_Store` のコピーを使い、選曲と実ファイルを確認します。

### 容量と最終照合

機器設定の確定後、まず録音と変換を済ませます。対話実行では全曲数・総演奏時間・実バイト数を確認してから、候補を使う場合は `use`、変更する場合はフォルダのパス、中止は `cancel` と入力します。既定先が未接続でも準備できます。

`write Mix --stage --dry-run` は読み取り専用です。`write Mix --stage` で準備だけを行い、`ready` イベントまたは結果の `prepared_id` を使って `write --prepared ID --output DIRECTORY --dry-run` で出力先を確認します。末尾の `--dry-run` を外すと書き出しに進みます。録音・変換済みのファイルは容量不足でも保持されます。再試行には同じIDと新しいフォルダを指定してください。新しい計画と承認が必要です。照合完了で作業用コピーを片付けます。不要な準備一式は同じ設定で `write --prepared ID --discard` を使います。改変や不一致があれば停止します。

`file_bytes` は出力先選択前の合計です。出力先確定後はファイルごとに割当単位で切り上げ、フォルダ・補助ファイルの余裕を加えます。追加は新規分のみで全件再利用なら0 Bです。全入替の消去前は総容量から全曲の必要量を引き、負なら消去しません。**消去後に実測した空きが不足または不明なら書き込みは0件で停止します。消去済みの内容は戻りません。** `capacity_phase` の before_erase は総容量、after_erase と before_write は実測空きとの比較です。0 Bと不明は別です。

照合済みは書き込み後の最終再読込に合格した曲数です。不一致・消失時は未確認の曲と履歴を調べ、既存ファイルを保護してから再試行してください。

合成専用CLIと新規領域で `tests/evaluation-reserved.sh CLI ROOT FINDER_SAMPLE`、隔離した Mix と Record の環境で `tests/evaluation-capacity.sh CLI LOG OUTPUT UNIT_BYTES` と `tests/evaluation-readback.sh CLI ROOT` を Bash で実行します。4 KiB と32 KiBで実割当と照合し、仮想媒体でのみ空きを制限して消去実績と照合します。合成Mixで tests/evaluation-ready.sh CLI LOG NEW_DIRECTORY も実行してください。

一時指定と既定の保存先は、濁点を含む名前でも同じフォルダに対して同じ計画を返します。GUIは選択時のUTF-8表記もCLIに渡します。CLIはその表記が引数と同じフォルダ実体を指すことを確認し、計画IDと実行時の再確認で交換を拒否します。合成版で `tests/evaluation-target.swift` を `gui/Companion.swift` と一緒にコンパイルし、Mix と Player を設定した環境でCLIの絶対パスと新しい試験フォルダ名を渡します。

### 準備の有効期間と実績

`write --prepared ID --stage --dry-run` で出力先なしに再利用を確認できます。`can_retry` と `next_action` は現在の準備に対する回答です。既定先変更・一時変更・取消後も同じ準備から再計画します。選曲・曲順・使用機器を変える場合は該当する準備を破棄してください。GUIの終了時と異常終了後の次回起動時には、CLIが所有を確認できたGUI用の作業ファイルだけを整理します。録音キャッシュや別の単独CLIの準備は残ります。`cleanup_pending` が正なら残ったファイルを確認してください。

録音は正常な限り再利用します。従来の `--rerecord` 指定でも正常な録音は置き換えません。録音が欠落した場合や内容の破損を確認した場合だけ、その曲の録音承認を求めます。索引不整合時は作業を止めて確認します。準備済みの一時音源は所定の場所にあり、内容の SHA-256 が一致すれば交換後も使えます。所有不明のファイルは削除しません。`next_action=recheck` の場合はアクセスを回復して同じ準備IDで再確認し、`prepare` の場合は全曲を再準備して書き出し先を再確認します。

新規・既存・競合は計画です。書き出し結果と `config jobs` の `written` と `verified` は別々の実績で、未確認は残存や消去を意味しません。次のプレビューで残存を確認してください。
