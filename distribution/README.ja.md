[English](README.md) / [日本語](README.ja.md)

# Boombox Tools の配布と検証

Boombox Tools は、10コマンドを含む1つのHomebrewパッケージとして配布する。Formula名は `boombox-tools`。この手順では、専用のHomebrewで配布候補を作成し、インストールしたコマンドを検証する。

## 回帰試験による配布判定

1.4.0からはbottle作成とローカルでの配布確定時（公開再開を含む）にCI記録全体を再検査する。候補のソースで候補ディレクトリの絶対パスを指定し、`bash tests/regression.sh verify-record "$candidate/verification.json"` を実行する。独立した前提確認と必須スイートの全項目が一覧と一致し、全件合格していること。欠落・重複・FAIL・BLOCKEDは配布停止。元の記録は非公開で保管し、[復旧後](../tests/MANUAL.ja.md#回帰試験の判定)に対象版のCIを再実行して新しい記録を確認する。実機受入や公開承認は別途必要。

## 既存リポジトリの更新

公開履歴を継承し、製品コミットをローカルの公開準備用 main とソースタグ `vX.Y.Z` にそろえる。現行の Formula はそのまま残す。配布タグ `boombox-tools-vX.Y.Z` は公開処理で同じ製品コミットに作成する。開発ブランチ、検証記録や承認書を送信しない。

### 初回作成時のみ

初版のソース用タグは `v1.0.1`、配布用タグは `boombox-tools-v1.0.1`。どちらも受け入れた同じコミットを指すようにする。

初回コミットを作成する場合は、公開対象を確認した作業ディレクトリのルートで次のコマンドを実行する。保存先には未作成の絶対パスを指定する。この操作でGitHubへの送信やタグ作成は行わない。

```bash
bash distribution/scripts/prepare-initial-history.sh "$HOME/boombox-tools-1.0.1"
```

作成先には `main` の初回コミットだけが入る。作成者名は Boombox Tools、メールはGitHubの非公開用アドレス、日時はビルド元のコミット時刻を使う。ファイルの内容と実行属性を照合し、差があれば停止する。個人情報などの点検は別途行う。以降のコマンドはリリース対象のリポジトリのルートで実行する。

## ローカル候補の作成

[ビルド手順](../BUILD-SPEC.ja.md) に従ってローカル CI に合格した原本を用意する。`CI_DIR` はその出力ディレクトリ、`ISOLATED_BREW` は現在の PATH と別の専用 Homebrew の実行ファイル、`CANDIDATE` はリポジトリ外の新しい保存先。いずれも絶対パスで指定する。

```bash
bash distribution/scripts/build-release-candidate.sh "$PWD" "$CI_DIR" "$ISOLATED_BREW" "$CANDIDATE"
(cd "$CANDIDATE" && shasum -a 256 -c SHA256SUMS)
```

原本から bottle を作成し、最終候補を再導入して `brew test`、全ファイルの照合、署名検証、10コマンドのリンク先・版・コミット・ヘルプを確認する。`Formula/boombox-tools.rb` と `archives/` の原本・最終 bottle は一組で保管する。`bottles/` の検証用 JSON と各種ログは非公開とする。

## 隔離試験

```bash
bash distribution/tests/release-builder.sh
bash distribution/tests/release.sh
bash distribution/tests/test-release-homebrew.sh --installed "$ISOLATED_BREW" "$EVIDENCE" "$PORT" "$CANDIDATE"
```

最初の2本はローカルの模擬試験。最後の試験は、空の専用Homebrew、新しい絶対パスの保存先、未使用ポート、数値版の検証済み候補を使う。ローカルHTTPSサーバーからの匿名取得、インストール、再インストール、削除を確認する。専用環境に登録済みのtapや同名コマンドがあると停止する。2つの候補間で更新を試す場合は、末尾の引数を `"$EARLIER" "$CANDIDATE"` とし、バージョン番号の小さい順に指定する。

`--installed` では最終版の manifest に記録されたコミットから試験コードを取り出し、導入したパッケージでMP3のピーク補正、検査異常時の保存防止、変換中の入力差し替えと再実行を検証する。結果は順に `mp3_peak.log`、`mp3_peak_failures.log`、`mp3_input.log` に残る。さらにAACの変換、既存AAC・MP3の無変換コピーと異常系を検証し、`aac.log` に残す。`conversion_integrity.log` にはパケット境界・途中での切断、正常な高サンプリング周波数の変換、出力の1フレーム欠落の検査結果を残す。

続けて合成音源の書き出し・録音・MP3 変換、`converted/` をコピー元にした一時 exFAT イメージへの書き込みまで同じインストール先で検証する。試験ごとに専用ラベルを生成し、マウント元と媒体を照合する。既存の実カードは操作しない。結果は `installed-acceptance.txt` と、照合したコミット、bottle の SHA-256、曲のハッシュ、コピー順で確認する。オプションを省略した場合は配布経路だけを検証する。自動試験と受入記録を区別する。

## 公開用tapと隔離試験

[利用者向けの手順](../README.ja.md#homebrewでインストールする)では、ソースと同じGit URLを明示して `vasco9244/boombox-tools` を登録する。bottleの作成、導入記録、SBOM、隔離試験のtap名もこれにそろえる。隔離試験はローカルHTTPSを使うため、公開後は別途、認証情報や製品のキャッシュがない環境で実際の公開URLからの取得を確認する。

## 受入記録

非公開の `acceptance.json` に対象の `commit`、原本の `sha256`、最終 `bottle_sha256` を記録する。両方式とも数値版 CI の版・コミット・実ファイル・`automated: "passed"` を照合する。

- 実機で受け入れる場合は [実機試験](../tests/MANUAL.ja.md) を行い、`method: "manual"`（従来記録では省略可）、`manual: "accepted"`、`tested_at`、実施した `checks`（library、convert、write-sd を含む）を記録する。
- 所有者がレビューによる受入を明示した場合に限り `method: "review"`、`decision: "accepted"`、`owner_approved: true`、`accepted_at`（UTC、秒単位の ISO 8601、末尾 Z）、`version` を記録する。CI と受入の `manual` は `unverified` のまま。実機用 checks は記入せず、未実施範囲を `untested` の文字列配列に残す。
- レビュー方式では同じ非公開ディレクトリの `review.md` にレビュー対象の完全 SHA を含め、`review` に対象の `commit`、文書の `sha256`、`verdict: "passed"` を記録する。祖先関係と全差分を確認し、`diff_checked: true` と `git diff --no-ext-diff --no-textconv --binary --no-renames REVIEW_SHA PRODUCT_SHA` の出力の SHA-256 を `diff_sha256` に記録する。数値版 verification.json の SHA-256 は `verification_sha256`。最終版を再検証し、`revalidation` の dev_ci、numeric_ci、distribution、fresh、upgrade、virtual_media にそれぞれの結果を記録する。全項目が `passed` のときだけ進める。

## リリース前の確認

Boombox Tools は `GPL-3.0-or-later` で配布する。Homebrewで導入したライセンス全文と謝辞は `$(brew --prefix boombox-tools)/libexec/Resources/` の `LICENSE` と `THIRD_PARTY_NOTICES.md` にある。

リリース説明に、配布タグから取得できる対応ソースのリンクを掲載する。原本とbottleはどちらもビルド済みのため、配布期間中は同じコミットのソースも提供する。公開時にはリンクを匿名で開き、ビルド手順、スクリプト、Formulaのテンプレート、ライセンス文書が含まれることを確認する。

- 公開先は `vasco9244/boombox-tools`。公開する履歴・ブランチ・タグ・全ファイル・ライセンスを確認し、個人情報や認証情報、音源、非公開の記録を除外する。ソースのコミットが変わった場合は、ビルドと受入試験をやり直す。
- `distribution/scripts/publish-release.sh prepare` は受入済みの原本、最終 bottle、検証済み Formula、承認内容の原稿を非公開領域に用意する。ソースの `vX.Y.Z` と配布用の `boombox-tools-vX.Y.Z` が指すコミットを一致させる。受入記録のハッシュを承認対象に含め、公開時と再開時にも同じ記録を照合する。
- 実際の公開は自動実行しない。`review.json` の対象ハッシュを照合し、機能・権利の承認と情報開示の承認を個別に記録する。公開済みリポジトリの履歴の起点、受入済みコミット、Formula 更新の親を審査し、リリースの不変性を確認する。明示的な公開指示がある場合に限り `--publish` を使用する。
- 公開時の添付は原本、最終 bottle、`SHA256SUMS` の3点。匿名取得した内容の一致を確認してから `Formula/boombox-tools.rb` だけを更新する。既存の版やタグは置き換えない。下書きでは Latest を変えず、正式公開時だけ Latest を指定し、Formula の更新前に確認する。既存版の再検証では Latest を設定し直さない。公開設定はこのスクリプトから変更しない。
- 準備時の `main` は製品タグと同じコミットとする。公開処理の再検証では、直後に通常ファイルのFormulaだけを更新したコミットでも、承認済みの原本とbottleから再生成したFormulaと全バイト一致する場合に限り扱える。他の差分や追加コミットがあれば停止する。
- 1.3.0以降の説明文では変更点、導入と更新、互換性、注意事項、対応ソースを英語、日本語の順に確認する。導入後の英語ヘルプと署名済みの日英各9項目の用途説明も照合する。

## 非公開の開発版確認

クリーンな `VERSION-dev` の検証済み展開物を含む配布フォルダと空きの専用環境で同じビルダーを使います。導入側は別の専用環境を使い、導入試験の `--installed` の前に `--development` を付けます。更新試験は旧数値版の候補、今回の開発候補の順です。最後の候補だけが開発版で、VERSION に -dev を付けた版に限定します。HTTPS と Git はローカル試験用で公開しません。正式版受入では数値版の検証済み候補に対して `--development` を外し再実行します。

## 輸出管理と公知特例

1.3.0以降は、ソース送信後、初回公開処理と再開時に、公開先の製品タグ `v<版>` を注釈付きの場合もコミットまでたどり、承認対象の完全SHAと照合します。同じツリーでも別コミットは拒否し、匿名取得した全ファイルの照合も続けます。下書き作成、添付ファイル**各1点**の送信、正式公開、Formula更新の各書き込みの直前に、製品タグと承認に結び付いたUTC当日の判定を再確認します。失効した時点で次の送信を止め、再判定・再承認後は既存の添付を検証して不足分だけを送ります。

1.3.0から正式版ごとに実施する。開発版の調査は暫定扱いとする。ソース、タグ、下書き、添付のいずれも審査が終わるまで外部へ送らない。リリース前の直接pushは禁止する。管理外の手動送信をスクリプトだけで防ぐことはできない。

1. Gitの外にある所有者専用のリリース管理領域に、今回専用の空き作業先を用意する。`PRIVATE` は権限700の絶対パス、`STAGE` はその直下の未使用の絶対パスとする。前回の製品タグと検証済みの数値版、最終候補を指定する。ローカルのmainと製品タグの確定、受入記録には従来の承認条件を適用する。

```bash
umask 077
control=distribution/scripts/export-control.sh
publish=distribution/scripts/publish-release.sh
bash "$control" inspect "$CI_DIR" "$CANDIDATE" "$PREVIOUS_TAG" "$PRIVATE/inspection"
bash "$publish" prepare "$PWD" "v$(cat VERSION)" "$CI_DIR" "$CANDIDATE/bottles" "$PRIVATE/acceptance.json" "$STAGE"
```

2. `inspection/export-draft.json` を基に非公開の作業用JSONを作る。前版との差分、暗号関連の呼び出し箇所、実行ファイルのリンク先、収録一覧、部品表（SBOM）、ライセンス、再配布条件を突き合わせる。コードをたどり独自暗号、暗号化・復号、CryptoKit、SHA-256の用途、HTTPS、外部コマンド、配布される自己診断の動作を実物で確認する。外部依存と同梱物を分け、対応ソースとビルド手順を含め無償で誰でも取得できるか調べる。検索結果や部品表だけで判定しない。
3. 判定日に最新の公式資料を開き、条項・URL・確認日と根拠を記す。外為法・外国為令、貿易外省令9条2項9号で、既に公知の情報、今回の公知化を目的とする最初の提供、対応ソース公開後のプログラムを別々に検討する。該非判定を省略するなら特例の要件を先に満たす根拠を記す。規制非該当、公知特例による許可不要、規制適用対象外、要追加確認を区別する。用途・相手先、キャッチオール、経済制裁、EAR（15 CFR §§734.3、734.7、734.17、742.15(b)、740.17）、GitHubの貿易管理方針も確認する。暗号のソースと実行形式の違いを検討し、許可・届出・報告ごとに不要の理由又は完了証跡を記す。ECCNを推定で確定しない。
4. 判定者は事実、判断理由、前回との差、リスク、再判定条件を記録する。保留中は「要追加確認」のままとする。確認が完了した場合だけ `status` を「確認完了」、確認済みの項目を真、未解決一覧を空にする。判定日時はUTCの秒単位、各資料の確認日は同じUTC日とする。`bash "$control" seal "$PRIVATE/decision.json" "$STAGE"` で日本語の記録と機械照合用記録を `export-decisions/<SHA-256>/export-compliance.md` と同名のJSONに保存する。既存の記録は上書きしない。所有者は既存の公開審査で両方を確認し、`review.json` の承認用コピー `$PRIVATE/approval.json` に判定のダイジェストを `export_control_sha256` として記録する。機能・権利と情報開示の承認、対象コミット、履歴の起点、Formulaの親も必要。機械照合は法的な判断や所有者承認を代行しない。
5. 明示承認後のみ、確認済みの公開用作業ツリーを `PUBLIC_CHECKOUT` に指定して順に実行する。ソース送信時は製品タグのコミットとFormula更新前のmainが一致していること。

```bash
bash "$publish" --push-source "$PWD" "$STAGE" "$PRIVATE/approval.json" "$PUBLIC_CHECKOUT"
bash "$publish" --publish "$PWD" "$STAGE" "$PRIVATE/approval.json" "$PUBLIC_CHECKOUT"
```

再開時も必要な段階から同じ検査を通す。日付、規定、機能、依存、配布条件、成果物、公開範囲が変われば最新の資料で再審査し、新しい記録を承認対象にする。公開前に製品タグ、公開後に配布タグのソースを匿名取得して全ファイルを照合し、公開添付3点の一致とともに `export-postchecks/` へ毎回別に追記してからFormulaを更新する。不一致は停止して調査する。判定・調査・承認・照合の実記録はGit、Issue、PR、公開文書、配布物、Formula、公開ログやCI成果物に含めない。
