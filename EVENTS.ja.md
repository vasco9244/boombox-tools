[English](EVENTS.md) / [日本語](EVENTS.ja.md)

# 1.4.0 のコマンド連携

各コマンドを引数配列で起動し、まず単独の `--capabilities` で製品版、コミット、パッケージの通信仕様 `schemas` と、そのコマンドで使える逐次操作 `events` を得る。これだけでは設定を作らず、アプリや外部サイトに接続せず、媒体や許可も調べない。版や操作が未対応なら実行を見送り、対応する製品を選び直す。旧版の能力は推定しない。

対応コマンドで `--events` が先頭の場合、廃止した言語指定、`--quiet` と `--verbose` の競合・重複でも `started`、`error`、最後に1回の `result` を返します。操作は `invalid`、エラーコードと理由は `usage.invalid`、終了値は2です。

## 操作別対応表

各名の先頭に `boombox-` を付ける。ライブラリ参照とミュージックの操作（Apple Events）、キャプチャ、ファイルや外部媒体へのアクセスにはmacOSの許可が必要になることがある。全てにテキストのヘルプ・版表示がある。表の「逐次」以外は `--events` に未対応。

| 名前 | 入力・通常出力 | 逐次 | 必要なもの・対話・外部接続・変更 |
|---|---|---|---|
| tracks | アルバム・プレイリスト、一覧、曲順・処理予定。text、曲のTSV、単一JSON | selection（選曲1件のみ） | ライブラリ、ミュージック照合、形式検査にffprobe等。通常の同名候補は選択。再生なし |
| config | 機器設定。一覧、表示JSON、設定ファイル | list / show / resolve / validate / check-medium | 照会は読み取りのみ。媒体確認時だけdiskutil。設定保存・標準指定・媒体登録は従来のCLI。登録は対話、媒体消去の承認とは別 |
| export | 選曲と保存先。予定、音源、ログ、曲順、プレイリスト | plan / export | ライブラリ、ミュージック照合、FFmpeg・ffprobe。通常の同名候補は選択。実行時にファイル作成 |
| record | 選曲・保存先か再開JSON。予定、音源、セッション、ログ、プレイリスト | plan / test / record / resume | ライブラリ、Apple Events、FFmpeg。「ミュージック」の再生音だけを直接録音する。試し録音でも再生・録音し、変更した設定の復元を試みる |
| convert | 現在のフォルダ、形式・条件。予定または converted/ と集計 | plan / convert | FFmpeg・ffprobe。対話なし。媒体不要。本実行は新規保存 |
| writesd | 現在のフォルダ・接続媒体。計画または消去・コピー | plan のみ | ffprobe、diskutil、hdiutil。計画は非破壊。実書き込みは通常のTTYでラベル確認が必要 |
| info | ミュージックの選択1曲からテキスト | なし | Apple Events。変更なし。取得分を表示、部分失敗・応答欠落は非0 |
| import-file | 直下のファイル。予定と登録状況、任意のリスト | なし | Apple Events、FFmpeg・ffprobe。登録の対話承認なし。本実行はファイル作成・登録 |
| import-ytdlp | URL、予定・取得結果、任意のリスト | なし | Apple Events、yt-dlp、FFmpeg・ffprobe。予定でもサイト照会あり。任意のブラウザ認証に許可が必要な場合あり。本実行は取得・登録 |
| orphans | メディアフォルダ。診断と私有ログ | なし | ライブラリ、Apple Events。通常もログ作成。ゴミ箱移動はTTY選択・承認のみ |

ミュージック自身のクラウド同期や再生に伴う通信はアプリの設定に従う。取り込みやURLの自動照会は行わない。CLIの案内は英語で表示する。GUIは含まない。

## 呼び出し

```sh
boombox-tracks --events --playlist "試験"
boombox-export --events --dry-run --album "試験"
boombox-record --events --dry-run --playlist "試験"
boombox-config --events --resolve --for convert --dry-run --format aac
boombox-config --events --resolve --for writesd --dry-run --format aac --shuffle
boombox-config --events --validate Player '{"format":"flac","volume":"MUSIC"}'
boombox-convert --events --dry-run --format aac
(cd converted && boombox-writesd --events --dry-run --format aac)
```

先頭に1回だけ `--events`。形式指定や一覧表示との併用は不可（configの設定一覧は対応）。曖昧なら対話に入らず停止する。通常のオプション順、ID指定、形式と上限の意味は[CLI仕様](CLI-SPEC.ja.md)に従う。export・record・convert で `--dry-run` を外すと実際に処理する。writesd の逐次出力は `--dry-run` 必須。未対応の入口は実行前に終了2。引数をシェルコマンドに連結しない。

### 設定

`config --events` の既定は `--list`。`--show [名前]`、`--resolve [--for convert|writesd] [今回の条件]` は保存済みの profiles、標準 default_profile（空＝未選択）、選択元 selection（builtin、default、explicit）、上書き overrides、適用値 resolved を返す。設定ファイルは版1。AACの新規圧縮は256 kbps。無変換で元の音質は変更しない。

照会では `--resolve` の直後に対象を明示し、対応するコマンドと同じ引数（計画なら `--dry-run` も）を渡す。応答の `resolution_target` で照合する。指定省略時は convert、媒体名や順序のオプションがある場合だけ writesd とする。変換目標192 kbpsに一時上限128 kbpsを指定すると変換は config.invalid。書き込みでは継承した圧縮目標を外し、転送する実ファイルに上限を適用する。照会では設定も媒体も変更しない。

保存済みのプロファイル名が `--` で始まると、`boombox-config --events --list` と `--events --show` は `config.name` を返して終了する（終了コード2）。設定ファイルは変更しない。`config.json` をバックアップして `profiles` 内の名前を修正し、`default_profile` がその名前を参照していれば併せて直してから再実行する。

新規は `--validate 名前 JSON`。JSONの直前に `--editing 元名` または `--duplicate 元名` を入れると、編集・複製案（selection=draft）を検査する。編集時だけ自分の名前を重複から外し、同じ媒体名なら元の登録を保持。複製・媒体変更・外部入力のUUIDは登録に使わない。名前、重複、媒体名の不備は config.name、config.duplicate、config.volume。registered は登録の有無。medium_status は unregistered / unchecked、明示的な `--check-medium [--profile 名前]` の照合で matched / mismatch。取得エラーなら接続・登録を確認する。保存・削除・初期化・登録は逐次操作に含めない。

## 受信規則

- 従来の [1.0](CLI-v1.schema.json) の単一応答と [2.0](CLI-v2.schema.json) の各行を別々に扱う。製品、通信、設定、セッションは独立した版。非互換変更は通信版を更新する。未知の任意フィールドは読み飛ばせる。
- stdout は UTF-8、BOMなし、LFごとに1オブジェクト。stderr は人向け。両方を並行して読み、バイト列をLFで区切ってから復号する。文字列内の U+FEFF は保持する。生のパスや曲名はローカルでのみ扱う。各行で schema_version、command、run_id（UUID）、seq（1から連続）、type、data を検証する。
- started で operation を得る。progress は stage、completed、total、unit（items、tracks、seconds、bytes）。total=null は未確定、0は空。応答受信時刻と完了数を別々に管理する。段階の分母を使い、百分率を平均しない。stop_requested は停止要求。最終行とプロセス終了まで完了にしない。
- plan は選曲、設定、媒体、集計、個々の処理予定。settings は設定照会。entry は媒体上の erase / retain の範囲。verification は検査の試行、全チャンネルのサンプル数、超過数、ピークdBFS（無音はnull）。item_finished は実行内の item_id、1始まりの ordinal、state、曲別 reason_code。artifact は実ファイルの path、kind、verified と、取得できた対応元・SHA-256。
- convert の output_format は出力候補の形式。copy_only では指定形式にかかわらず、除外時も input_format と同じ。除外曲は action=exclude、state=excluded で、出力先 target も artifact もない。
- warning / error は code、message、retryable、details と該当時の item_id。曲別の details.ordinal は1始まりの整数。変換失敗では文字列の source、取得できた場合に target・形式と整数の sample_rate_hz も渡す。未知のコードはコードと説明を提示し、自動で実行しない。エラーが permission.denied なら許可と所有者、tool.missing ならツールとPATHを確認する。data.display_key は表示用の辞書キー。例えば progress.inspect は「形式確認」、warning.artwork.unavailable は「表紙なし」。CLIの長い説明は message、画面の見出しはキー別に翻訳する。制御には状態とコードを使う。
- 制御可能な終了では最後に1回の result。counts は item_finished の状態別件数（なければ0）、artifacts は artifact の一覧、effects はログ・セッション・設定復元・媒体等の結果、summary は操作別の集計。status は success / partial / failed / cancelled、reason は実行全体の理由。exit_code を実プロセスと照合する。SIGINT は sigint / 130、SIGTERM は sigterm / 143。機械側の利用者取消は user_cancel / cancelled / 130 として扱う。通常の対話型writesdの取消は従来どおり終了0で変更なし。
- 同じ item_id の確定は高々1回。停止時にも skipped、matched、保存済みの曲はそのまま残し、未着手曲には取消を付けない。受理した信号は stop_requested と実行全体の cancelled で確認する。録音中の無音は capture.silent、範囲の不一致・取得不能は playback.range_mismatch / playback.range_unavailable。曲別理由とその error を照合する。同じ原因を実行全体で再通知しない。全体の record.failed と復元失敗 restore.failed は区別する。
- 判定は行ごとのSchema検証と実行全体の照合を併用する。JSONオブジェクトのキー順は不問、配列順は保持する。状態・理由・終了値、明細・集計、成果物の通知と最終一覧を突き合わせる。保存した変換音源は copy / encode とし、入力、出力、検証済みの実ファイルとハッシュを確認する。媒体計画は単独の設定・媒体行と、両者を含む計画行を区別し、approval=not_requested、形式別曲数、総バイト数、順序、保存名、消去対象、空き容量と変更なしを照合する。
- 終端欠落・重複・終端後のデータ、壊れた行、別実行、未知の必須形式、順序・件数・終了コード矛盾は結果不明。部分完了や停止時も保存済み分を記録し、未確認分を成功・失敗に足さない。自動再試行や次工程への移行を止める。

### 選曲・明細・成果物の照合

- 選曲の tracks はコレクション全体の曲数。録音の `--from` や `--limit` で選んだ範囲は元の曲順を保つ。各曲の計画にある ordinal は1から tracks の範囲で重複させず、item_id と occurrence を明細、成果物まで対応付ける。
- 録音の recordable は選んだ範囲の録音対象数。計画の record または sample の件数と照合し、skip は含めない。完了時は予定した各曲の結果を1件ずつ確認する。saved は record.saved、再開で照合済みの matched は resume.matched。remaining は対象数から両者を重複なく引く。再開の事前確認では resume.matched と保存待ちの resume.pending はどちらも skipped。照合済みの前者だけを残数から引き、どちらも成果物には加えない。record.sample は全長録音の完成数に含めない。
- 範囲を限定した成功、部分完了、停止を区別する。途中で停止した場合、未送信の計画・明細を補わず、確定した分と残数だけを確認する。計画、試し録音、部分完了、停止では自動進行しない。成功の表示と失敗理由の混在、件数や対応の矛盾は結果不明として拒否する。
- 受け渡す音源は保存・照合済みの各出現につき1件で、出力パスも一意とする。別の出現で同じ曲IDや同じSHA-256を持つことは許す。無変換の copy は入出力形式が同じで、指定形式、passthrough、copy_only のいずれかで許された形式に限る。encode は指定形式への変換で、同じ形式への再圧縮もある。

## 工程のつなぎ方

1. 整備が必要なときだけ登録済みを除いた新規登録を選曲候補にする。作業音源からの変換、変換済みフォルダからの媒体検査にも直接進める。飛ばした工程と未承認の操作に成功印を付けない。
2. 選曲全体の順序、ID、範囲などの署名 selection と各出現の番号で occurrence を作る。item_id を別実行に持ち越さない。選曲署名が違えば再選曲する。照合済みの全長音源だけを occurrence の集合に加える。saved と再開時の matched は重複加算しない。試し録音は秒で表示し sample は0曲。表紙警告は音声保存の失敗に含めない。playlist_layout が compilation の場合、playlist_ordinals と playlist_count はタグ確定後の完成分。M3U8の作成結果は送信しない。旧1.2の m3u8 は過去の記録用に受理する。録音セッション版3は resume_check 後の残数を録音の分母とし、settings_restore が failed なら保存分を保ったまま設定を手動確認する。
3. 変換は discover → inspect → names → plan または convert / verify。予定は encode / copy / exclude、判定不能は unknown。予定取得では保存や全長検証を約束しない。実行後は source と対応する今回の照合済み音源だけを渡し、existing、試し、除外、未確認、M3U8は含めない。空、全件除外、全件既存は empty、all_excluded、all_existing。
4. 媒体識別 → 選曲 → 元ファイル確認 → media_scan → 容量・名前・元ファイル再検査。0曲なら選曲後停止。変換と連携する場合、成果物と計画の絶対パス・SHA-256を一対一で照合する。余分な曲、不足、差し替えは再確認する。独立実行では履歴不要。計画の position と target を表示順とは別に保持する。plan_id はその実行限り。再計画、媒体、設定、ソース、消去対象、順番、保存名の変更で失効する。計画IDで承認できない。検査は sd_write.state=unchanged、deleted=0、copied=0。消去は管理用の付随ファイルを含む項目数、コピーは全バイト照合した曲数。部分変更・切断は再検査する。自動復旧しない。

### 変換の進捗と保存先

- discover / inspect は入力件数。names で保存先を調べた時点で、既存の通常ファイル、除外、判明した失敗を除いた新規処理数を convert と verify の分母に固定する。全件既存・全件除外なら両方とも0/0。入力がなければ discover で終了する。
- verify は保存前の転送適合確認を通った数、convert は実際に保存した数。途中で出力が現れたら既存として保持し、予定時にあったものが消えたら失敗にする。途中の失敗・中断・対象外への変更で完了数を水増ししない。照合後に保存できないこともある。次工程には最終結果で照合できた成果物だけを渡す。
- 本実行は入力ルート直下に一時作業場所を作る。予定・実行とも入力ルートの書き込み・検索権限が不足すれば workspace.permission、確認後の一時領域作成失敗は workspace.create で終了1。予定では入力ツリー外に限って一時領域を使う。
- 予定では出力先を変更せず、既存の親（未作成なら直近の既存祖先）の書き込み・検索権限を確認する。作成不可は output.unavailable、入力同士の保存名競合は output.conflict。保存時の権限、空き容量、別のボリュームでの名前の同一性、同時変更までは保証しない。実行時にも保存先と入力を再検査し、排他的に保存する。

## 匿名化した実出力

設定なしの `boombox-config --events --list` と、空名の `boombox-config --events --validate '' '{}'`。実行IDだけを置換した。

```jsonl
{"command":"boombox-config","data":{"display_key":"started.list","operation":"list"},"run_id":"00000000-0000-4000-8000-000000000001","schema_version":"2.0","seq":1,"type":"started"}
{"command":"boombox-config","data":{"default_profile":"","display_key":"settings","medium_status":"unregistered","overrides":{},"profiles":{},"registered":false,"resolved":{"channels":"preserve","copy_only":false,"dry_run":false,"format":"mp3","layout":"preserve","order":"ascending","passthrough":[],"profile":"","quality":"V0","volume":"SCR-B2"},"selection":"builtin"},"run_id":"00000000-0000-4000-8000-000000000001","schema_version":"2.0","seq":2,"type":"settings"}
{"command":"boombox-config","data":{"artifacts":[],"counts":{},"display_key":"result.completed","effects":[],"exit_code":0,"reason":"completed","status":"success","summary":{}},"run_id":"00000000-0000-4000-8000-000000000001","schema_version":"2.0","seq":3,"type":"result"}
```

```jsonl
{"command":"boombox-config","data":{"display_key":"started.validate","operation":"validate"},"run_id":"00000000-0000-4000-8000-000000000002","schema_version":"2.0","seq":1,"type":"started"}
{"command":"boombox-config","data":{"code":"config.name","details":{},"display_key":"error.config.name","message":"[config.name] Check the name.","retryable":false},"run_id":"00000000-0000-4000-8000-000000000002","schema_version":"2.0","seq":2,"type":"error"}
{"command":"boombox-config","data":{"artifacts":[],"counts":{},"display_key":"result.config.name","effects":[],"exit_code":2,"reason":"config.name","status":"failed","summary":{}},"run_id":"00000000-0000-4000-8000-000000000002","schema_version":"2.0","seq":3,"type":"result"}
```
