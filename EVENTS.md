# 1.2.0 のコマンド連携

各コマンドを引数配列で起動し、まず単独の `--capabilities` で製品版、コミット、パッケージの通信仕様 `schemas` と、そのコマンドで使える逐次操作 `events` を得る。これだけでは設定を作らず、アプリや外部サイトに接続せず、媒体や許可も調べない。版や操作が未対応なら実行を見送り、対応する製品を選び直す。旧版の能力は推定しない。

## 操作別対応表

各名の先頭に `boombox-` を付ける。ライブラリ参照とミュージックの操作（Apple Events）、キャプチャ、ファイルや外部媒体へのアクセスにはmacOSの許可が必要になることがある。全てにテキストのヘルプ・版表示がある。表の「逐次」以外は `--events` に未対応。

| 名前 | 入力・通常出力 | 逐次 | 必要なもの・対話・外部接続・変更 |
|---|---|---|---|
| tracks | アルバム・プレイリスト、一覧、曲順・処理予定。text、曲のTSV、単一JSON | selection（選曲1件のみ） | ライブラリ、ミュージック照合、形式検査にffprobe等。通常の同名候補は選択。再生なし |
| config | 機器設定。一覧、表示JSON、設定ファイル | list / show / resolve / validate / check-medium | 照会は読み取りのみ。媒体確認時だけdiskutil。設定保存・標準指定・媒体登録は従来のCLI。登録は対話、媒体消去の承認とは別 |
| export | 選曲と保存先。予定、音源、ログ、曲順、プレイリスト | plan / export | ライブラリ、ミュージック照合、FFmpeg・ffprobe。通常の同名候補は選択。実行時にファイル作成 |
| record | 選曲・保存先か再開JSON。予定、音源、セッション、ログ、プレイリスト | plan / test / record / resume | ライブラリ、Apple Events、FFmpeg、音声キャプチャまたは入力。機器一覧は通常のみ。試しも再生・録音あり。設定変更後に復元を試みる |
| convert | 現在のフォルダ、形式・条件。予定または converted/ と集計 | plan / convert | FFmpeg・ffprobe。対話なし。媒体不要。本実行は新規保存 |
| writesd | 現在のフォルダ・接続媒体。計画または消去・コピー | plan のみ | ffprobe、diskutil、hdiutil。計画は非破壊。実書き込みは通常のTTYでラベル確認が必要 |
| info | ミュージックの選択1曲からテキスト | なし | Apple Events。変更なし。取得分を表示、部分失敗・応答欠落は非0 |
| import-file | 直下のファイル。予定と登録状況、任意のリスト | なし | Apple Events、FFmpeg・ffprobe。登録の対話承認なし。本実行はファイル作成・登録 |
| import-ytdlp | URL、予定・取得結果、任意のリスト | なし | Apple Events、yt-dlp、FFmpeg・ffprobe。予定でもサイト照会あり。任意のブラウザ認証に許可が必要な場合あり。本実行は取得・登録 |
| orphans | メディアフォルダ。診断と私有ログ | なし | ライブラリ、Apple Events。通常もログ作成。ゴミ箱移動はTTY選択・承認のみ |

ミュージック自身のクラウド同期や再生に伴う通信はアプリの設定に従う。取り込みやURLの自動照会は行わない。フルの英語表示やGUIは含まない。

## 呼び出し

```sh
boombox-tracks --events --playlist "試験"
boombox-export --events --dry-run --album "試験"
boombox-record --events --dry-run --playlist "試験"
boombox-config --events --resolve --aac --shuffle
boombox-config --events --validate Player '{"format":"flac","volume":"MUSIC"}'
boombox-convert --events --dry-run --aac
(cd converted && boombox-writesd --events --dry-run --aac)
```

先頭に1回だけ `--events`。形式指定や一覧表示との併用は不可（configの設定一覧は対応）。曖昧なら対話に入らず停止する。通常のオプション順、ID指定、形式と上限の意味は[CLI仕様](CLI-SPEC.md)に従う。export・record・convert で `--dry-run` を外すと実際に処理する。writesd の逐次出力は `--dry-run` 必須。未対応の入口は実行前に終了2。引数をシェルコマンドに連結しない。

### 設定

`config --events` の既定は `--list`。`--show [名前]`、`--resolve [今回の条件]` は保存済みの profiles、標準 default_profile（空＝未選択）、選択元 selection（builtin、default、explicit）、上書き overrides、適用値 resolved を返す。設定ファイルは版1。AACの新規圧縮は256 kbps。無変換で元の音質は変更しない。

新規は `--validate 名前 JSON`。JSONの直前に `--editing 元名` または `--duplicate 元名` を入れると、編集・複製案（selection=draft）を検査する。編集時だけ自分の名前を重複から外し、同じ媒体名なら元の登録を保持。複製・媒体変更・外部入力のUUIDは登録に使わない。名前、重複、媒体名の不備は config.name、config.duplicate、config.volume。registered は登録の有無。medium_status は unregistered / unchecked、明示的な `--check-medium [--profile 名前]` の照合で matched / mismatch。取得エラーなら接続・登録を確認する。保存・削除・初期化・登録は逐次操作に含めない。

## 受信規則

- 従来の [1.0](CLI-v1.schema.json) の単一応答と [2.0](CLI-v2.schema.json) の各行を別々に扱う。製品、通信、設定、セッションは独立した版。非互換変更は通信版を更新する。未知の任意フィールドは読み飛ばせる。
- stdout は UTF-8、BOMなし、LFごとに1オブジェクト。stderr は人向け。両方を並行して読み、バイト列をLFで区切ってから復号する。生のパスや曲名はローカルでのみ扱う。各行で schema_version、command、run_id（UUID）、seq（1から連続）、type、data を検証する。
- started で operation を得る。progress は stage、completed、total、unit（items、tracks、seconds、bytes）。total=null は未確定、0は空。応答受信時刻と完了数を別々に管理する。段階の分母を使い、百分率を平均しない。stop_requested は停止要求。最終行とプロセス終了まで完了にしない。
- plan は選曲、設定、媒体、集計、個々の処理予定。settings は設定照会。entry は媒体上の erase / retain の範囲。verification は検査の試行、全チャンネルのサンプル数、超過数、ピークdBFS（無音はnull）。item_finished は実行内の item_id、1始まりの ordinal、state、曲別 reason_code。artifact は実ファイルの path、kind、verified と、取得できた対応元・SHA-256。
- warning / error は code、message、retryable、details と該当時の item_id。曲別の details.ordinal は1始まりの整数。変換失敗では文字列の source、取得できた場合に target・形式と整数の sample_rate_hz も渡す。未知のコードはコードと説明を提示し、自動で実行しない。エラーが permission.denied なら許可と所有者、tool.missing ならツールとPATHを確認する。data.display_key は表示用の辞書キー。例えば progress.inspect は「形式確認」、warning.artwork.unavailable は「表紙なし」。CLIの長い説明は message、画面の見出しはキー別に翻訳する。制御には状態とコードを使う。
- 制御可能な終了では最後に1回の result。counts は item_finished の状態別件数（なければ0）、artifacts は artifact の一覧、effects はログ・セッション・M3U8・設定復元・媒体等の結果、summary は操作別の集計。status は success / partial / failed / cancelled、reason は実行全体の理由。exit_code を実プロセスと照合する。SIGINT は sigint / 130、SIGTERM は sigterm / 143。機械側の利用者取消は user_cancel / cancelled / 130 として扱う。通常の対話型writesdの取消は従来どおり終了0で変更なし。
- 終端欠落・重複・終端後のデータ、壊れた行、別実行、未知の必須形式、順序・件数・終了コード矛盾は結果不明。部分完了や停止時も保存済み分を記録し、未確認分を成功・失敗に足さない。自動再試行や次工程への移行を止める。

## 工程のつなぎ方

1. 整備が必要なときだけ登録済みを除いた新規登録を選曲候補にする。作業音源からの変換、変換済みフォルダからの媒体検査にも直接進める。飛ばした工程と未承認の操作に成功印を付けない。
2. 選曲全体の順序、ID、範囲などの署名 selection と各出現の番号で occurrence を作る。item_id を別実行に持ち越さない。選曲署名が違えば再選曲する。照合済みの全長音源だけを occurrence の集合に加える。saved と再開時の matched は重複加算しない。試し録音は秒で表示し sample は0曲。表紙警告は音声保存の失敗に含めない。M3U8は playlist_ordinals で別に確認する。録音セッション版3は resume_check 後の残数を録音の分母とし、settings_restore が failed なら保存分を保ったまま設定を手動確認する。
3. 変換は discover → inspect → names → plan または convert / verify。予定は encode / copy / exclude、判定不能は unknown。予定取得では保存や全長検証を約束しない。実行後は source と対応する今回の照合済み音源だけを渡し、existing、試し、除外、未確認、M3U8は含めない。空、全件除外、全件既存は empty、all_excluded、all_existing。
4. 媒体識別 → 選曲 → 元ファイル確認 → media_scan → 容量・名前・元ファイル再検査。0曲なら選曲後停止。変換と連携する場合、成果物と計画の絶対パス・SHA-256を一対一で照合する。余分な曲、不足、差し替えは再確認する。独立実行では履歴不要。計画の position と target を表示順とは別に保持する。plan_id はその実行限り。再計画、媒体、設定、ソース、消去対象、順番、保存名の変更で失効する。計画IDで承認できない。検査は sd_write.state=unchanged、deleted=0、copied=0。消去は管理用の付随ファイルを含む項目数、コピーは全バイト照合した曲数。部分変更・切断は再検査する。自動復旧しない。

## 匿名化した実出力

設定なしの `boombox-config --events --list` と、空名の `boombox-config --events --validate '' '{}'`。実行IDだけを置換した。

```jsonl
{"command":"boombox-config","data":{"display_key":"started.list","operation":"list"},"run_id":"00000000-0000-4000-8000-000000000001","schema_version":"2.0","seq":1,"type":"started"}
{"command":"boombox-config","data":{"default_profile":"","display_key":"settings","medium_status":"unregistered","overrides":{},"profiles":{},"registered":false,"resolved":{"channels":"preserve","copy_only":false,"dry_run":false,"format":"mp3","layout":"preserve","order":"ascending","passthrough":[],"profile":"","quality":"V0","volume":"SCR-B2"},"selection":"builtin"},"run_id":"00000000-0000-4000-8000-000000000001","schema_version":"2.0","seq":2,"type":"settings"}
{"command":"boombox-config","data":{"artifacts":[],"counts":{},"display_key":"result.completed","effects":[],"exit_code":0,"reason":"completed","status":"success","summary":{}},"run_id":"00000000-0000-4000-8000-000000000001","schema_version":"2.0","seq":3,"type":"result"}
```

```jsonl
{"command":"boombox-config","data":{"display_key":"started.validate","operation":"validate"},"run_id":"00000000-0000-4000-8000-000000000002","schema_version":"2.0","seq":1,"type":"started"}
{"command":"boombox-config","data":{"code":"config.name","details":{},"display_key":"error.config.name","message":"[config.name] 名前を確認してください","retryable":false},"run_id":"00000000-0000-4000-8000-000000000002","schema_version":"2.0","seq":2,"type":"error"}
{"command":"boombox-config","data":{"artifacts":[],"counts":{},"display_key":"result.config.name","effects":[],"exit_code":2,"reason":"config.name","status":"failed","summary":{}},"run_id":"00000000-0000-4000-8000-000000000002","schema_version":"2.0","seq":3,"type":"result"}
```
