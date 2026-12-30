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
bash tests/evaluation-recording-store.sh "$B" "$D/recording-store"
bash tests/evaluation-scale.sh "$B" "$D/qa"
bash tests/evaluation-acceptance.sh "$B" "$D/acceptance"
bash tests/evaluation-migration.sh "$B" "$D/migration"
bash tests/evaluation-config-size.sh "$B" "$D/config-size"
bash tests/evaluation-album-tags.sh "$B" "$D/album-tags"
bash tests/evaluation-comments.sh "$B" "$D/comments"
bash tests/evaluation-url-comments.sh "$B" "$D/url-comments"
bash tests/evaluation-history.sh "$B" "$D/history"
for i in 68 69 70 71 72; do bash tests/evaluation-recheck.sh "$B" "$D/case$i" "$i"; done
bash tests/evaluation-bridge.sh "$D/cli" "$D/bridge"
bash tests/evaluation-image.sh "$B" "$D/qa" --scale
bash tests/evaluation-destinations.sh "$B" "$D/qa"
```

最後の2試験は新規の仮想exFATだけを使用する。最後の試験は消去承認待ちの間に作成元を確認したイメージを切断し、別の同名イメージに交換する。テストスクリプトはイメージのパスと接続先を検査し、試験版のCLIは指定されたラベルのディスクイメージだけを全入れ替えの対象にする。試験は同じ qa を使って順に行う。繰り返すときは新しい D を使う。#10 の指定PNGのコピーから左側だけを取り出す場合は `bash scripts/evaluation-icon.sh "$PNG" "$D/icon"` を使う。原本と生成物をリポジトリに保存しない。

模擬本録音は新しい合成環境で `bash tests/gui-take.sh generate "$BOOMBOX_FIXTURE/take.m4a"` を使う。起動前に実ファイルが24ビットALAC・180秒であることを検査する。既存の試験音源を検査する場合は `generate` を `check` に替える。録音保存試験では16ビット入力の拒否と、復号音声が同じ24ビット入力での同一キャッシュ再試行も確認する。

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

## CLI単体の再試験（#50〜#72）

* 取り込み元と登録用コピーの作成先が重なる場合は拒否する。既登録の判定には登録先の音声を最後まで復号できることが必要。全件失敗は failed、成功と失敗の混在は partial とし、どちらも終了値1。経過時間は先頭の処理から測る。
* config migrate は形式1の全機器について、変換前に許可キー、型、形式とビットレート、上限、コピー専用の制約、順序と配置を検査する。矛盾する場合は旧設定を書き換えない。変換後に1 MiBを超える設定は保存もエクスポートもしない。移行後に要確認の機器は、設定を見直してから使用する。
* 録音をアルバムに再利用するときは、現在の曲名、アルバム名、アーティスト、アルバムアーティスト、曲番号、ディスク番号を出力用コピーに反映し、未設定も照合する。キャッシュは変更しない。
* #68 アルバムでは通常音源にも再利用した録音にも現在の曲名・アルバム・アーティスト・アルバムアーティスト・曲番号・ディスク番号を反映する。任意項目の解除も新規出力と既存照合の両方で検査する。タグの変更だけでは音声を再圧縮しない。古い出力は上書きしない。プレイリストは選曲順とコンピレーションの規則を維持する。
* #69 旧形式のMP3では品質省略時もV0（可変）を引き継ぐ。計画は quality が V0、bitrate_kbps は null。保存後は測定値を表示する。上限が320 kbps未満のV0は移行時に needs_review とし、設定の見直しを求める。固定値は指定どおりに符号化できる場合だけ使用する。条件内の音源は無変換を優先する。
* #70 設定ファイルはUTF-8のJSONで入力・保存とも最大1 MiB。形式移行・読み込み・取り込み・書き出し・変更で同じ制限を適用する。
* #71 #72 ファイル、フォルダ、URLの登録用コピーに管理タグを付けない。write は旧識別子に見える文字列も利用者コメントとして扱い、末尾の改行・空白を保持する。過去の登録分は清掃しない。
* 取り込み履歴は XDG_CACHE_HOME（既定 ~/.cache）の boombox-tools/cache.sqlite3 の imports に保存する。ライブラリID、種別、入力キー（ファイル全体のSHA-256またはサイト名と動画ID）、曲の永続ID、登録日時だけを記録する。録音の takes とは別に管理し、録音整理時もDBごと削除しない。取り込みに録音用SSDは不要。--dry-run は履歴を更新しない。
* 再試行は履歴の永続IDから登録と音声を再確認する。曲が削除済みなら再登録できる。実体欠落・破損、照会失敗、DB障害は成功扱いしない。旧版登録分、履歴消失、別Macでは重複する場合がある。履歴を自動再構築しない。登録後に履歴保存だけ失敗した場合は、再試行前にミュージックで確認する。
* 媒体識別子の形式が不正な場合は設定を更新しない。通常保存でも選曲外を含む参照先との重複を事前と書き込み前に調べる。保存先の差し替えは output.changed、全入れ替えでの媒体変更は media.changed。
* 固定選曲の短縮や空化は selection.changed。読み取りだけの部分照会では、同じ選曲を保存済みの場合だけ selection_id を返す。開始通知後の中断は cancelled の終端結果1件、終了値130。
* 検証済みでない録音索引行は要確認とし、新規録音件数・秒数は未確定とする。試し録音の秒数は指定長と選んだ録音範囲の短い方を使う。アルバム用の再利用では保存時に現在の曲名などを反映して照合し、録音原本は変えない。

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

## 内部評価版GUI

Apple Silicon、macOS 27.3.1以降。リポジトリ直下で `bash scripts/build-gui.sh "$NEW_ABSOLUTE_DIR" "$ICON_PNG"`。末尾に --fixtures を付けると別識別子の合成試験専用版です。原画は採用済みの原本を使います。通常版に試験ドライバーは含まれません。同梱した Contents/MacOS/boombox はGUIを起動せずに単独でも使えます。外部のFFmpegとyt-dlpを利用します。

取り込みではファイル・フォルダ・URLを指定し、計画を確認してから登録します。選曲で読み込み、アルバムを並べるかプレイリスト1件を選び、選曲を確定します。チェックした曲だけを使えます。チェックなしは全曲です。設定で機器を作り、出力先を指定し、プレビュー後に開始します。準備は任意です。未参照音源は診断だけです。設定画面で言語を再読み込みできます。[翻訳ガイド](../TRANSLATING.md)

--events に --approval-events を追加した実行中の prepare / write に限り、同じプロセスのパイプで承認します。approval の run_id、request_id、kind と answer を1行のJSONで返します。録音とフォルダ保存は別々の yes、消去は実ボリューム名のUTF-8完全一致が必要です。応答は保存しません。取消時は処理済みの内容が残り得ます。config jobs で作業を確認し、準備は --resume、出力は選曲とシャッフル順を再取得して再計画します。通常保存は照合済みファイルを再利用します。媒体の部分追記・自動再消去はありません。未確認の媒体は内容を確認して新たに全入れ替えを承認します。

評価用Caskは隔離した領域だけで使用します。新旧のコマンドは異なります。旧スクリプトを点検し、既存の同名コマンドがあれば停止します。旧設定の保存後、設定から移行します。成功時のみ旧形式を置き換えます。旧録音は移行しません。更新・再導入・削除には同じ隔離領域を使い、設定・キャッシュ・原本や出力は残します。復旧時は評価版を外し、旧版のリンクと退避した設定を確認して戻します。実機、ネットワーク、署名・公証、一般配布は別途検証します。

### 履歴からの再選択と書き込みの確認

再選択後の曲番号は元の出現位置を示します。曲名順に表示しても、同じ曲が繰り返されても、詳細・準備・書き込みはチェックした出現位置を対象にします。GUIは固定した選曲内の位置に変換して `--items` を渡します。

保存方式や対象が応答と異なる場合、対象を変更した場合、取り外しを検知した場合は開始できません。対象を確認してプレビューし直してください。曲別の警告は該当行をクリックすると理由を確認できます。次の処理後も「結果と再開」から直近30件の実行の警告を参照できます。これはアプリ起動中の表示履歴で、CLIの再開用記録とは別です。

合成試験版のビルド後、リポジトリ直下から `bash tests/gui-review/check.sh "$FIXTURE_BUILD" "$NEW_ABSOLUTE_DIR"` を実行します。引数は合成試験版アプリを含むビルド先と未作成の試験先です。標準の表示サイズで試験用ウインドウの履歴・選曲・開始・警告を操作します。選曲と出力は同梱合成CLI、計画の異常と警告は試験専用の応答で確認します。仮想媒体との結合は別途 `tests/gui.sh` で確認します。

### #47 隔離Caskと起動許可

Finderからの起動時も、Caskを導入したHomebrewの `bin` から ffmpeg、ffprobe、yt-dlp を探します。導入先の手入力やシェルの設定変更は不要です。新規導入・更新・再導入時にCaskがアプリ本体の拡張属性 `local.boombox.evaluation.prefix` に導入元を記録します。GUIは `bin/boombox` と Caskroom の両方がこのアプリを指すことを照合します。CLI自体は常にこのアプリ内の実行ファイルを起動します。アプリを手動で移動、複製しないでください。

設定の技術情報の `tools` と `tool_paths` で各コマンドの有無とパスを確認してください。導入元を照合できない場合や必要なツールが足りない場合は、他のHomebrewを使わず、導入元で依存関係とリンクを確認してから再起動してください。URL取り込みにはyt-dlpも必要です。合成版のURL試験は設定を無視した版照会のみを実行し、音源は取得しません。`bash tests/evaluation-cask.sh "$NORMAL" "$FIXTURE" "$NEW_DIR"` は別の探索先との競合、欠落、リンクの不一致、合成音源の取り込みも確認します。Finderと起動中のDockは各導入段階で別途目視確認します。

Apple Silicon搭載Mac、macOS 27.3.1以降で、まず通常版と合成試験版を別々に用意します。両方とも現行のラジカセのアイコンです。以下は内部評価専用です。日常のHomebrewや公開tapでは実行しません。

1. 専用のMacアカウントまたは仮想環境で、専用Homebrew、アプリ導入先、HOME、XDG_CONFIG_HOME、XDG_CACHE_HOME、Homebrewのキャッシュとログ、録音・作業フォルダを分離します。Finderはターミナルの環境変数を継承するとは限りません。設定画面の実効パスと技術情報で版、コミット、ffmpeg、ffprobe、yt-dlpを確認します。
2. ビルド直後のアドホック署名版で梱包だけを調べる場合は `bash scripts/evaluation-cask.sh diagnostic "$APP" "$STAGE" 1` を使います。APPはアプリ本体の絶対パス、STAGEは既存の親の下の未作成ディレクトリです。末尾の正整数は内部Caskの改訂番号です。ローカルのZIP、Casks配下の定義、SHA256SUMSを生成します。起動可否は別に測ります。改変拒否と最小OSの境界値も `bash tests/evaluation-cask.sh "$NORMAL_BUILD" "$FIXTURE_BUILD" "$NEW_DIR"` で検査できます。
3. 専用prefixの空のローカルtapに検査済みの定義を配置します。BREWは専用brewの絶対パス、CASKはそのtapの完全名を含む評価用Cask名です。既存の同名アプリやコマンドがあれば止めます。導入は `"$BREW" install --cask --appdir="$APPS" "$CASK"`。アプリとリンクの管理はHomebrewに任せます。導入だけで設定移行やDB作成を行いません。
4. GUIを閉じて `bash tests/evaluation-cask-installed.sh "$PREFIX" "$APPS" "$APP" "$COMMIT" "$NEW_DIR"` で元のアプリ、リンク先、完全SHA、機能、各ヘルプと実行時間を確認します。GUIを使わない場合も入口は `"$PREFIX/bin/boombox"` です。Finderからも起動し、日英の製品マークとFinder、起動中のDockを目視します。合成試験版は合成ライブラリの指定が必要です。
5. macOSが起動を拒否したら、拒否通知は「完了」で閉じて中断します。提供元と検査値を確認し、所有者本人に「システム設定」→「プライバシーとセキュリティ」で対象を確認するよう依頼します。「このまま開く」がある場合、許可するかは本人が決めます。追加の起動確認で同じボタンが出た場合も本人に引き継ぎます。項目がなければ保留にします。全体設定の変更、隔離属性の削除、連続再試行は行いません。個別許可後の結果と初回起動、Gatekeeper評価を分けて記録します。
6. 1.4.0導入済みの別環境で旧設定を退避し、旧コマンドを保ったまま新入口と移行内容を確認します。選曲者、既定機器、変換制約、順序を検査し、旧ラベルだけで媒体を確定しません。必要なら退避後に旧Formulaをunlinkします。失敗時は評価用Caskだけを外し、競合を調べて旧Formulaをlinkします。強制上書きは禁止です。新しい改訂を用意して同じ導入先で upgrade、reinstall、uninstall を試し、元の設定、SQLite、録音、未完了記録、保存済みファイルの検査値を比較します。zapは使いません。

配布審査用には別途、許可されたDeveloper IDとAppleの公証が必要です。署名の明示的な許可がある場合のみ `bash scripts/evaluation-cask.sh sign "$APP" "$COPY" "$IDENTITY_SHA1"` で別のコピーに同梱CLI、アプリの順で署名します。タイムスタンプ取得には外部通信が発生します。公証への提出は自動化していません。別途承認された公証とチケット添付の後、`package` を `diagnostic` の代わりに使うと署名、公証チケット、Gatekeeperのいずれかが不合格なら梱包を停止します。2.0.0の公開作業と1.4.0のFormula変更はこの手順に含みません。
