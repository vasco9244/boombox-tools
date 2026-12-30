# Boombox Tools GUI translations / GUI翻訳ガイド

Copy gui/Locales/en.json to a UTF-8 file named after a BCP 47 tag such as fr.json or fr-CA.json. Keep a flat object of unique string keys. Translate only the values. Keep the names of files, commands and settings unchanged. Empty values, extra keys, repeated keys, control characters and new placeholders are rejected. Omitted keys fall back to the bundled language, then English. Keep both tracks.one and tracks.other together or omit both. The only variable is {count}, a non-negative integer. Use it exactly once in each plural. The default singular is 1, French uses 0 and 1. Languages without a singular can repeat the same wording. For example, use “Titre {count}” and “Titres {count}”. This small evaluation grammar does not cover all plural systems.

Place your copy under ~/.config/boombox-tools/locales/ or the equivalent absolute XDG_CONFIG_HOME root. In Settings click Reload language files and select your language in the sidebar. Check light and dark modes, narrow windows, long names and status messages. Critical confirmation prompts use the trusted bundle. Do not include personal paths or credentials. Run `bash tests/gui-checks.sh` from the repository root. Submit just the translation JSON in a pull request against the applicable source branch when available. CI requires complete en and ja dictionaries. Missing keys in other dictionaries are reported as warnings. Approved translations are bundled on the next build.

## 日本語

gui/Locales/en.json を複製し、fr.json や fr-CA.json のようにBCP 47の言語タグで命名します。UTF-8の平坦なJSONで値だけを翻訳します。重複キー、余分なキー、空文字、制御文字、変数の変更は不可です。tracks.one と tracks.other は対で翻訳し、非負整数の {count} を各1回使います。語順は変更できます。単数は通常1、フランス語は0と1です。単複を区別しない場合は同じ訳を両方に入れます。複雑な複数形は今後の課題です。

~/.config/boombox-tools/locales/（絶対パスの XDG_CONFIG_HOME 指定時はその配下の boombox-tools/locales/）に置き、設定で言語ファイルを再読み込みします。左下で選択し、画面幅、外観、長い曲名と進捗を確認します。欠落項目は同言語の同梱版、その次に英語を使います。重要な確認操作の文言は同梱版に限定します。個人情報は含めません。リポジトリ直下で `bash tests/gui-checks.sh` を実行し、対象ブランチの公開後に翻訳JSONだけのPull Requestを提出できます。日英の欠落はエラー、追加言語は警告です。採用後はビルド時に自動で収録されます。
