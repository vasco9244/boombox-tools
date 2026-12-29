# 1.9.0-dev 内部評価用 CLI

仕様と進捗の正本は [#12](https://github.com/vasco9244/boombox-tools/issues/12) と関連Issue。正式版1.4.0のFormula、10コマンド、VERSIONと既存CIは互換性の回帰検査用に維持する。この評価用の実行入口は `boombox` だけ。旧コマンドの起動や表示の解析はしない。公開、日常利用向けのインストール、2.0.0への切り替えは対象外。

## 評価の順序

1. #48 のCLIを単独ビルドし、#17 の取り込み、#46 の選曲・準備、#49 の変換判定、#38 の保存の順に検証する。
2. CLI単体についてWorkの独立した確認を受ける。実際の「ミュージック」での結合確認は、専用環境・テストライブラリで行う。
3. #10 のSwiftUIは同梱CLIの操作・結果表示に限定する。選曲、変換、照合、消去を再実装しない。#47 の内部Caskで同一ビルドを組み合わせ、隔離環境で移行と更新を確認する。

## ビルドと試験

Apple Silicon、macOS 27.3.1以降。既存のSwift、JXA、FFmpeg、URL用yt-dlpを使用する。SQLiteはOSのものを使う。各出力先は新規の絶対パス。テスト版はApple Eventsの代わりに合成応答を使う。実行前にテスト版の印を照合し、本物のデータや録音を使用しない。

```sh
D=$(mktemp -d "$PWD/build/evaluation.XXXXXXXX")
bash scripts/build-evaluation.sh "$D/cli"
bash scripts/build-evaluation.sh "$D/fixture" --fixtures
B="$D/fixture/bin/boombox"
bash tests/evaluation.sh "$B" "$D/qa"
bash tests/evaluation-flac.sh "$B" "$D/qa"
bash tests/evaluation-reuse.sh "$B" "$D/qa"
bash tests/evaluation-scale.sh "$B" "$D/qa"
bash tests/evaluation-image.sh "$B" "$D/qa" --scale
```

最後の試験だけが新規の仮想exFATを扱う。テストスクリプトはイメージのパスと接続先を検査し、試験版のCLIは指定されたラベルのディスクイメージだけを全入れ替えの対象にする。試験は同じ qa を使って順に行う。繰り返すときは新しい D を使う。#10 の指定PNGのコピーから左側だけを取り出す場合は `bash scripts/evaluation-icon.sh "$PNG" "$D/icon"` を使う。原本と生成物をリポジトリに保存しない。

## 利用例と確認項目

以下は専用環境での例。通常版のCLIは「ミュージック」のアクセス権を使う。URLでは外部通信が発生する。取り込みの本実行は登録内容を変更する。選曲は「ミュージック」内に限定し、フォルダからの入力は取り込みだけで受ける。

```sh
boombox --capabilities
boombox config
boombox config profile Radio '{"formats":["mp3"],"max_bitrate":192}'
boombox config default Radio
boombox import "./Purchased" --dry-run --format json
boombox tracks "Mix A" --format json
boombox tracks select --album-id "$ALBUM_ID" --items 1,3 --format json
boombox tracks info "Mix A" --items 1
boombox prepare "Mix A" --dry-run
boombox prepare --resume "$PREPARE_RUN_ID" --dry-run
boombox write "Mix A" --output "$DEST" --dry-run --events
boombox config media
boombox orphans "$MEDIA_FOLDER" --format json
```

* 名前は完全一致。複数はアルバムのみ。明示IDと名前は併用しない。選曲の固定には tracks select。順番・再生範囲・重複を照合し、異なるライブラリや変化した選曲からは再開しない。
* 準備は機器がなくても可能。録音が必要なときはターミナルでの確認後に「ミュージック」の再生を開始し、直接録音する。試し録音は本録音の照合対象外。参照診断での移動は対話端末の --trash だけ。
* 通常保存は既存の書き込み可能なフォルダを --output で指定する。指定の誤りを全入れ替えに切り替えない。無変換とタグ変更を区別し、既存の変換済みファイルは照合記録が必要。機器の formats と preferred、形式別 limits、layout（album / artist / flat）、order（ascending / descending / shuffle）を使う。シャッフルは計画の seed を --seed で再指定する。
* 全入れ替えは既存データを消去する。SCR-B2 の暗黙指定はない。--volume で実ラベルを指定し、消去直前に改めて端末で実ラベルを入力する。未承認・入力終了時は消去しない。消去後の取消で旧データは戻らない。実媒体による評価は行わない。選曲外の原本を含むライブラリの参照と、保存記録に残る通常保存先・録音領域・未完了の作業場所を確認する。消去承認後も再照合し、重複や不確実な状態では消去を始めない。
* 設定は XDG_CONFIG_HOME、録音索引と作業用は XDG_CACHE_HOME の各 boombox-tools 配下。絶対パス以外はそれぞれ ~/.config、~/.cache を基点とする。旧設定は読み取り時に移行案を返し、config migrate または設定保存で検証後に更新する。設定変更で音源を移動しない。jobs に選曲・実行・照合記録を保持する。

## 1.4.0 からの対応

| 旧操作 | 評価用 CLI | 独立した確認が残る箇所 |
|---|---|---|
| config | config | 旧設定への割り込みと復旧 |
| import-file / import-ytdlp | import | 実際の登録・権限・外部ネットワーク |
| tracks / info | tracks / tracks info | 実ライブラリの同名候補と形式 |
| orphans | orphans | 診断以外の操作は端末限定。移動直前に毎件照合し、一括処理は提供しない |
| export / record | prepare | 録音・再生中の中断と設定復元 |
| convert / writesd | write | 接続中の媒体交換・中断再開・GUIからの承認 |

## 応答と未完了の範囲

--format json は結果1件、--events は1行1件のJSON。protocol_version、version、commit、command、run_id、sequence、type を共通に使う。result は1回。status は ok（0）、failed（引数2・その他1）、partial（1）、cancelled（130）。selection.ambiguous は候補提示、selection.changed は再選曲、preparation.blocked は要確認、output.blocked は保存不能、media.changed は再照合、media.approval_required は対話待ちを意味する。理由と曲別状態を確認する。録音の回数と時間は重複を除き、未確定は null。録音予定秒数は操作全体の所要時間と異なる。

この段階では対話承認を機械向け出力から行えない。GUI専用の返信経路、媒体転送の途中再開、実際の録音・取り込み、外付け媒体の交換、ネットワーク切断、全機器条件、音質・メタデータの網羅的な評価は別途必要。既存1.4.0の試験と1.9.0の試験を区別する。
