# Developing Boombox Tools

## Scope

The public 1.4.0 line uses the `boombox-tools` Homebrew formula and ten `boombox-` commands. See the [public README](README.md) and [CLI](CLI-SPEC.md). The [internal evaluation](evaluation/README.md) uses a GUI and six subcommands of its bundled CLI. Keep their environments, tests and delivery routes separate.

## Standing development principles

From 1.9.1-dev onward, maintain the smallest specification and implementation and the necessary and sufficient tests to meet the user's goal. [GitHub Issues](https://github.com/vasco9244/boombox-tools/issues) are authoritative for specifications, defects and progress. [#123](https://github.com/vasco9244/boombox-tools/issues/123) governs this policy across versions.

1. **Simplicity.** Choose the simplest specification and implementation that meet the goal.
2. **Necessity.** Explain the use case and benefit. Avoid speculative exceptions, restrictions and state.
3. **Reconsider the specification.** For a defect, ask in order whether the requirement is necessary, whether it can be removed, whether existing logic can be shared, whether it can be simplified and whether new code is needed. Work autonomously within approved scope. Propose changes to user-visible behavior or acceptance criteria to the owner and record the decision in the issue before implementation.
4. **Separation of responsibilities.** The CLI owns business logic, state and safety decisions. The GUI starts the CLI, conveys inputs and answers and displays results and recovery guidance. For changes to both, fix and regression-test the standalone CLI first.
5. **Avoid duplication.** Share checks and calculations for the same purpose at the same stage. Retain revalidation after approval and final readback after writing.
6. **Minimum state.** Keep only necessary data for as long as needed. Always reuse valid recordings. Limit temporary converted audio to writing and retry.
7. **Proportionate testing.** Select tests by impact and potential harm. Consolidate equivalent checks on the same path. Retire tests specific to withdrawn requirements while preserving current protections and prior evidence.
8. **Data protection.** State the harm each safeguard prevents and its scope. Prevent mistaken erasure, unapproved overwrites, corruption and operations outside the target. Protect originals, recordings, settings, SQLite and protected existing outputs.

Codex implements, fixes, runs development regressions and reports results with issues open. Work independently accepts the fixed candidate, makes the final decision and closes only issues that pass independent verification. Follow the [test selection procedure](tests/MANUAL.md#test-selection).

## Operating rules
- Describe operations accurately. Identify applications, permissions, dependencies, storage and network use. Preserve import and session identifiers.
- Work privately and integrate tested commits into local dev. Require explicit owner instructions for release decisions, main, tags, visibility changes, distribution or installation and updates in the everyday environment. Never overwrite history or tags.
- Keep private notes, hardware logs and binaries out of Git. Use synthetic data. Automated tests must leave personal media, libraries, devices and everyday Homebrew untouched.
- Target Apple Silicon. Use macOS 27+ for the public line and follow the evaluation minimum for internal builds. Use Bash 3.2, Swift and JXA. Consult the owner before introducing languages or dependencies. No new Python dependency for development, testing or execution.
- Check command collisions and align help, specs, tests, inventory, signing, formula and delivery tests. Never force links. Maintain both languages together, including the manual and offline release notes.
- Follow [build](BUILD-SPEC.md) and [acceptance](tests/MANUAL.md) instructions for the public line. Use the internal guide for evaluation builds. Retest changed deliverables. Mark unchecked environments explicitly.
- From 1.3.0, before any release transfer, follow the [private export review](distribution/README.md#export-review). Include it in the owner's publication review. Never send evidence to Git, hosting, issues, packages or public logs. Use only synthetic fixtures for tests.

## Boombox Tools の開発

### 適用範囲

公開版1.4.0はHomebrew Formulaの `boombox-tools` で `boombox-` から始まる10コマンドを配布する。[公開版の説明](README.ja.md)と[CLI仕様](CLI-SPEC.ja.md)を参照する。[内部評価版](evaluation/README.ja.md)はGUIと同梱CLIの6サブコマンドで構成する。両者の環境、試験、配布経路を分ける。

### 恒久的な開発原則

1.9.1-dev以降、利用者の目的を達成するために必要な最小限の仕様、最小限の実装、必要十分な試験を維持する。[GitHub Issues](https://github.com/vasco9244/boombox-tools/issues)を仕様、不具合、進捗管理の正本とし、開発方針は各版に共通の [#123](https://github.com/vasco9244/boombox-tools/issues/123) に従う。

1. **単純性**　同じ目的を達成できる最も単純な仕様と実装を選ぶ。
2. **必要性**　利用場面と効果を説明する。仮定だけで例外、制約、状態を増やさない。
3. **仕様の再検討**　不具合には、仕様が必要か、廃止できるか、既存処理を共通化できるか、簡素化できるか、追加実装が必要かの順で検討する。承認済みの範囲では自律的に進める。利用者から見た動作や合格条件の変更は所有者に提案し、決定をIssueに記録してから実装する。
4. **責務の分離**　CLIが業務処理、状態管理、安全性判断を担う。GUIはCLIを起動し、入力と回答を伝え、結果と復旧方法を表示する。両方を変更する場合は単独CLIの修正と回帰試験を先行する。
5. **重複の排除**　同じ時点、同じ目的の確認と計算を共有する。承認後の再確認や書き出し後の最終読み戻しは維持する。
6. **状態の最小化**　必要な情報だけを必要な期間保持する。正常な録音は常に再利用し、変換済み一時音源は書き出しと再試行に限って扱う。
7. **試験の適正化**　変更の影響と故障時の被害に応じて試験を選ぶ。同じ経路で同じ挙動を確認する条件を統合する。廃止済み仕様だけの試験を整理し、現行の保護条件と過去の証跡を残す。
8. **データ保護**　安全策が防ぐ被害と適用範囲を明示する。誤消去、無承認の上書き、破損、範囲外操作を防ぎ、原本、録音、設定、SQLite、保護対象の既存出力を守る。

Codexは実装、修正、開発側回帰試験を行い、結果を記録してIssueを開いたまま引き渡す。Workが固定候補の独立受け入れと最終判定を行い、独立再検証に合格したIssueだけを閉じる。[試験範囲の選択](tests/MANUAL.ja.md#試験範囲の選択)に従う。

### 運用上の注意
- 利用者向けの名称は操作内容で表す。動作に必要なアプリ名、権限、依存関係、データの保存先や外部通信は明示する。登録済み音源や録音セッションの識別子を一括置換しない。
- 開発は非公開で行う。作業ブランチの変更は検証後に `dev` へ統合する。完成版の宣言、`main`、タグ、公開設定、配布、日常環境への導入・更新は所有者が明示した範囲に限る。履歴とタグを上書きしない。
- 個人の作業記録・実機試験のログやビルド済みバイナリはGitに入れない。テストデータは合成し、自動試験では実ライブラリ、音源、実カード、日常のHomebrewを変更しない。
- 対象はApple Silicon。公開版の最低OSはmacOS 27。内部版の最低OSは評価手順に従う。Bash 3.2、Swift、アプリ操作用のJXAなど既存技術を使う。新しい言語や依存関係は事前に相談する。開発・試験・実行に新たなPython依存を入れない。
- 公開コマンドの変更時は衝突の確認、ヘルプ、仕様、回帰試験、収録一覧、署名、Formula、配布試験をそろえる。既存のコマンドに対する強制リンクや上書きは行わない。
- 公開版は[ビルド手順](BUILD-SPEC.ja.md)と[実機試験](tests/MANUAL.ja.md)、評価版は内部評価版の手順に従う。配布物を変更した場合は検証をやり直す。検証していない環境を合格と報告しない。
- 仕様変更時は英語版と日本語版を同じ変更で更新する。実機試験手順と公開説明文のオフライン試験も両言語で確認する。
- 1.3.0以降の正式版では、初回の外部送信前に[輸出管理・公知特例の確認](distribution/README.ja.md#輸出管理と公知特例)を所有者の公開審査に含める。実記録・証跡はGit、外部サービス、配布物、公開ログに入れない。試験には架空の記録だけを使う。
