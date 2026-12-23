[English](README.md) / [日本語](README.ja.md)

# Boombox Tools の配布と検証

Boombox Tools は、10コマンドを含む1つのHomebrewパッケージとして配布する。Formula名は `boombox-tools`。この手順では、専用のHomebrewで配布候補を作成し、インストールしたコマンドを検証する。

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
- 1.3.0以降の説明文では変更点、導入と更新、互換性、注意事項、対応ソースを英語、日本語の順に確認する。導入後の日英ヘルプと署名済みの用途説明10項目も照合する。

## 非公開の開発版確認

クリーンな `VERSION-dev` の検証済み展開物を含む配布フォルダと空きの専用環境で同じビルダーを使います。導入側は別の専用環境を使い、導入試験の `--installed` の前に `--development` を付けます。更新試験は旧数値版の候補、今回の開発候補の順です。最後の候補だけが開発版で、VERSION に -dev を付けた版に限定します。HTTPS と Git はローカル試験用で公開しません。正式版受入では数値版の検証済み候補に対して `--development` を外し再実行します。
