[English](BUILD-SPEC.md) / [日本語](BUILD-SPEC.ja.md)

# Boombox Tools のビルドと検証

[VERSION](VERSION) に製品バージョン `1.4.0` を記載している。開発ビルドの版は `1.4.0-dev`。どちらも10コマンドを1つのパッケージに収める。

## ビルド環境

- Apple Silicon搭載Mac、macOS 27以降、macOS SDK 27以降の開発ツール
- Git、jq、FFmpeg、ffprobe、yt-dlp
- 変更をすべてコミットした作業ディレクトリ

`src/` に音源処理とアプリ連携、`packaging/` に起動処理、カード作成、配布物の構成、`distribution/` にHomebrewでの配布と検証の手順を収めている。

## 回帰試験の前提確認

1.4.0からは `build/` を作成後、`bash tests/regression.sh preflight "$PWD/build/check-$(uuidgen)"` で環境だけを確認できる。CIは本試験の前に必ず再確認する。[判定と再実行](tests/MANUAL.ja.md#回帰試験の判定)を参照。事前確認だけで製品の合格は決めない。

CIは `evidence/regression/` に `results.jsonl`、対象別のログ、`summary.json` を保存する。4項目の事前確認と必須スイートは別集計。過不足がなく全件PASSの場合だけ検証済みに進む。失敗時はCIが示す非公開の作業先の記録を残し、前提を復旧後、同じクリーンなコミットから `bash scripts/ci.sh` を再実行する。部分結果を流用しない。

## 開発ビルド

manifest の schemas は単一応答 1.0 と逐次応答 2.0 を列記する。各操作の対応範囲は実行ファイルの `--capabilities` を参照する。CIは[連携試験](tests/MANUAL.ja.md#連携試験)も実施し、検証ディレクトリの `evidence/events`、`evidence/review`、`evidence/media` に応答と仮想媒体の記録を残す。試験中にディスクイメージの作成・マウント・取り外しが必要。記録は配布アーカイブやGitに含めない。

リポジトリのルートで実行する。最初のコマンドはコンパイルせずにコマンド名、ヘルプ、版表示などを確認する。2つ目はビルドと自動試験を行う。

```bash
bash tests/check-cli.sh
bash scripts/ci.sh
```

CIは確定コミットの一時コピーを使い、arm64、macOS 27.0を対象にビルドする。4つのヘルパーアプリと単体実行ファイルにアドホック署名を付け、配布物のファイル一覧、署名、依存先、展開結果、SHA-256、Formulaを確認し、回帰試験を実行する。

展開先の末尾のリンクは `/` や `/.` で終わる指定も拒否する。実ファイルとmanifestを照合し、さらに収録パスを `packaging/public-files.txt` と照合する。録音は `test_record_audio` で合成Float32 CAFから実際の変換・サンプル照合・完成記録・再開までを検査する。署名や合成試験の成功と実機受入は別に扱う。

成果物は `build/deliveries/<version>-<commit>/` の原本、`expanded/`、`verification.json`、`SHA256SUMS`、ログ。成功時だけ `build/dev-current` が検証済みの展開先を指す。同じ版とコミットの組を上書きしない。インストールやタグ作成、公開は行わない。

ビルドしたコマンドは次のように確認できる。

```bash
build/dev-current/bin/boombox-tracks --version
build/dev-current/bin/boombox-convert --help
build/dev-current/bin/boombox-writesd --help
```

## 配布候補の作成

[配布手順](distribution/README.ja.md)に従ってリリース用のコミットを確定し、そのルートで版番号を指定してビルドする。

```bash
bash scripts/ci.sh "$(cat VERSION)"
```

数値版の検証はタグ作成や公開と独立して行える。製品タグ・配布タグの双方について既存の参照先を確認し、異なるコミットを指す名前は再利用しない。

- 検証専用のHomebrewとキャッシュを使い、Formula `boombox-tools` から最終配布用のbottleを導入する。10コマンドのリンク先、版、コミットを確認する。
- コマンド名の衝突は対象Macで `type -a`、インストール済みのパッケージとリンク、登録tap、`brew search` のFormulaとCask、`brew which-formula` の実行名索引を照合する。検索できない項目は未確認と記録し、強制リンクや上書きは行わない。
- [実機試験](tests/MANUAL.ja.md)の結果には、検証したコミットと原本・最終bottleのSHA-256を記録する。配布物やビルド元を変更したら再検証する。所有者がレビューでの受入を明示した場合は、[受入記録](distribution/README.ja.md#受入記録)に従い、実機の未確認範囲を残して最終版を再検証する。

## 公開前の確認

- 公開対象のソース、履歴、添付ファイル、配布物を確認する。作業中の音源、画像、実機の記録、個人情報、認証情報、ローカル設定を含めない。
- ライセンスは `GPL-3.0-or-later`。原本とbottleの両方で `Resources/LICENSE` と `Resources/THIRD_PARTY_NOTICES.md` をリポジトリの原文と照合する。外部ソフトウェアの配布条件も確認する。
- 配布バイナリと同じコミットのソースを、ビルド・インストール用スクリプトとともに入手できるようにする。リリース説明にある対応ソースへのリンクを確認する。
- ソースの公開、配布の開始、Formulaの更新は、それぞれ明示的な承認を得てから進める。

1.3.0以降の各正式版は、ソースや下書きを含む最初の外部送信より前に、数値版原本と最終bottleで[輸出管理・公知特例の確認](distribution/README.ja.md#輸出管理と公知特例)を済ませる。再開時も所定のソース送信・公開処理を通す。最新規定、検証済みの内容と対応ソースを確認し、公開後の匿名再取得結果を非公開で保存する。過去版への遡及適用はしない。開発ビルドと通常のCIに実際の判定記録は不要。

`bash distribution/tests/release-builder.sh` と `bash distribution/tests/release.sh` をオフラインで実行し、隔離、適用版の境界、ローカルへのソース送信、所有者承認、記録の欠落・改変、公開中断と再開、匿名取得の照合を試す。CIでも原本とbottleへの非公開情報の混入を検査する。

1.4.0以降のCLIヘルプは英語10件です。日英の許可用途説明は各9件。`tests/test_language.sh` ではOS言語を変え、同じ英語表示、旧引数の拒否、機械出力を検査します。表示の再生試験は `bash tests/test_presentation.sh` で単独実行できます。
