# Reusable Mac launcher · 実機用ランチャー

Use the repository copy of launch.command with gui-take.sh in its parent directory. Keep the same file on the same Mac and account. Approve the launcher itself if prompted. It grants no trust to an app. Use only your own locally built, signed synthetic app with a known full commit. Launch Services and normal macOS checks still apply to each build. If blocked, close the notice and stop that case. Never store credentials or remove quarantine. Do not package this directory.

同じMac・同じ利用者で、リポジトリ内のlaunch.commandを固定し、親のgui-take.shと一緒に使います。初回に求められたときだけランチャー自体を確認します。各アプリには通常の起動検査があります。対象は完全SHAの分かる自前の署名済み合成版に限定します。拒否時は通知を閉じ、その試験を止めます。認証情報を保存せず、隔離属性を消さないでください。このディレクトリは配布対象外です。

```sh
tests/launcher/launch.command "$APP" "$COMMIT" ja "$NEW_RUN" "$QA_BIN"
tests/launcher/launch.command "$APP" "$COMMIT" en "$NEW_RUN" "$QA_BIN"
```

Choose an absolute .app path, full commit, ja or en, a new absolute session path in a private directory, and an isolated bin containing ffmpeg, ffprobe and yt-dlp. You can also open launch.command in Finder and supply those five lines. Quit before switching. Reuse the session only for the same build. Press Shift-Command-S in the synthetic GUI to save its current view and structured result privately in the session directory. Compare launch.*/cli.json and build.sha256 with Settings. For the larger tests, after cancelling initial setup, run prepare-plans.sh with the synthetic CLI, the session directory and the completed evaluation-folders.sh directory. It creates 200 verified positions plus one PDF for the Large playlist. Only empty a disposable test folder.

Finderから開く場合も同じ順で、アプリ絶対パス・完全SHA・jaまたはen・専用の新規試験先・ffmpeg、ffprobe、yt-dlpがある専用binを指定します。終了後に対象を替え、別のビルドには新しい試験先を使ってください。合成版のShift＋Command＋Sで画面と応答を試験先に保存できます。設定画面とlaunch.*/cli.json、build.sha256を照合します。大規模試験は初回設定取消後にprepare-plans.shへ合成版CLI・試験先・evaluation-folders.shの完了先を指定します。Largeの200曲とPDFを用意します。空にする操作は破棄可能な試験フォルダだけで行います。
