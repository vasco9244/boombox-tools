# Boombox Tools 1.9.1-dev 内部評価版

[English](README.md) ・ [旧版の資料](README-190.ja.md)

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

毎回、空フォルダでも **add（追加）・empty（空にして書き出す）・cancel（取消）** を選びます。追加は他のファイルを保持し、照合済みの出力を再利用します。同名の競合があると追加できません。空にすると、指定先内の文書やサブフォルダも消去して全曲を書き出します。対象フォルダ自体、兄弟フォルダ、リンク先、保護対象のシステム項目は残ります。フルパス、内訳、見本と変換理由を確認してください。接続済みNASやSD、USBでも手順は共通です。フォーマットはしません。録音は別途yesで承認します。計画が変われば再確認します。切断や変更で停止したら、完了分と未確認分を確認して計画を取り直します。削除分は復元できません。並行編集は避けてください。

CLIの設定領域のsettings.jsonを使います。機器未設定でも出力先だけ登録できます。設定時には書き出しません。--outputは今回限りです。原本・キャッシュ・設定・作業先と重なる出力先は使えません。移行操作は不要です。保存時に旧設定と特定できたconfig.jsonだけを整理します。照会・プレビューでは整理しません。識別不能なファイルは残し、接続先の一時切断にも注意してください。

## 回帰試験

[ランチャー手順](../tests/launcher/README.md)を参照してください。専用の依存ツールを使い、tests/evaluation-folders.shには合成版CLI、tests/gui.shには合成版アプリ、tests/evaluation-cask.shには通常・合成の各ビルドディレクトリを渡し、最後に新しい記録先を指定します。すべて絶対パスです。旧版資料の媒体登録、品質指定、設定移行、独立した録音準備画面の試験は1.9.0専用です。
