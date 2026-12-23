# Developing Boombox Tools

Boombox Tools 1.3.0 prepares music from a Mac library for portable players. One Homebrew formula provides ten commands.

- The repository and formula are `boombox-tools`. Prefix public commands with `boombox-`. See [README](README.md) and [CLI](CLI-SPEC.md).
- Describe operations accurately. Identify applications, permissions, dependencies, storage and network use. Preserve import and session identifiers.
- Work privately and integrate tested commits into local dev. Require explicit owner instructions for release decisions, main, tags, visibility changes, distribution or installation and updates in the everyday environment. Never overwrite history or tags.
- Keep private notes, hardware logs and binaries out of Git. Use synthetic data. Automated tests must leave personal media, libraries, devices and everyday Homebrew untouched.
- Target Apple Silicon and macOS 27+. Use Bash 3.2, Swift and JXA. Consult the owner before introducing languages or dependencies. No new Python dependency for development, testing or execution.
- Check command collisions and align help, specs, tests, inventory, signing, formula and delivery tests. Never force links. Maintain both languages together, including the manual and offline release notes.
- Follow [build](BUILD-SPEC.md) and [acceptance](tests/MANUAL.md) instructions. Retest changed deliverables. Mark unchecked environments explicitly.
- From 1.3.0, before any release transfer, follow the [private export review](distribution/README.md#export-review). Include it in the owner's publication review. Never send evidence to Git, hosting, issues, packages or public logs. Use only synthetic fixtures for tests.

## Boombox Tools の開発

Boombox Tools は、Macの「ミュージック」で管理する音源からラジカセ用のSDカードを作るためのコマンド集。開発対象は `1.3.0` で、10コマンドを1つのHomebrew Formulaで配布する。

- リポジトリ名とFormula名は `boombox-tools`。外部コマンドにはすべて `boombox-` を付ける。コマンド名と用途の正本は [README.ja.md](README.ja.md) と [CLI仕様](CLI-SPEC.ja.md)。
- 利用者向けの名称は操作内容で表す。動作に必要なアプリ名、権限、依存関係、データの保存先や外部通信は明示する。登録済み音源や録音セッションの識別子を一括置換しない。
- 開発は非公開で行う。作業ブランチの変更は検証後に `dev` へ統合する。完成版の宣言、`main`、タグ、公開設定、配布、日常環境への導入・更新は所有者が明示した範囲に限る。履歴とタグを上書きしない。
- 個人の作業記録・実機試験のログやビルド済みバイナリはGitに入れない。テストデータは合成し、自動試験では実ライブラリ、音源、実カード、日常のHomebrewを変更しない。
- 対象はApple Silicon、macOS 27以降。Bash 3.2、Swift、アプリ操作用のJXAなど既存技術を使う。新しい言語や依存関係は事前に相談する。開発・試験・実行に新たなPython依存を入れない。
- 公開コマンドの変更時は衝突の確認、ヘルプ、仕様、回帰試験、収録一覧、署名、Formula、配布試験をそろえる。既存のコマンドに対する強制リンクや上書きは行わない。
- [ビルド手順](BUILD-SPEC.ja.md)と[実機試験](tests/MANUAL.ja.md)に従う。配布物を変更した場合は検証をやり直す。検証していない環境を合格と報告しない。
- 仕様変更時は英語版と日本語版を同じ変更で更新する。実機試験手順と公開説明文のオフライン試験も両言語で確認する。
- 1.3.0以降の正式版では、初回の外部送信前に[輸出管理・公知特例の確認](distribution/README.ja.md#輸出管理と公知特例)を所有者の公開審査に含める。実記録・証跡はGit、外部サービス、配布物、公開ログに入れない。試験には架空の記録だけを使う。
