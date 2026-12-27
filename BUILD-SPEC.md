[English](BUILD-SPEC.md) / [日本語](BUILD-SPEC.ja.md)

# Build and verification

[VERSION](VERSION) contains `1.4.0`. Development builds report `1.4.0-dev`. The ten commands ship together.

## Build host

Use a clean committed checkout on Apple Silicon with macOS and SDK 27 or later, development tools, Git, jq, FFmpeg, ffprobe and yt-dlp. `src/` contains native processing and application integration. `packaging/` contains launchers, card operations and package layout. `distribution/` contains delivery tools.

## Regression prerequisites

From 1.4.0, run `bash tests/regression.sh preflight "$PWD/build/check-$(uuidgen)"` after creating `build/` to check the host alone. CI repeats these checks before regression tests. See [diagnosis and retry](tests/MANUAL.md#regression-results). An independent probe cannot certify a product.

CI stores `results.jsonl`, per-target logs and `summary.json` in `evidence/regression/`. The four checks and the required suites have separate counts. Only a complete, consistent PASS advances to a verified delivery. On failure, use the private staging path printed by CI, keep its evidence and rerun `bash scripts/ci.sh` from the same clean revision after recovery. Never reuse partial results.

## Development

```bash
bash tests/check-cli.sh
bash scripts/ci.sh
build/dev-current/bin/boombox-tracks --version
build/dev-current/bin/boombox-convert --help
build/dev-current/bin/boombox-writesd --help
```

The first command checks documentation, commands, help and versions without compiling. CI checks out the exact revision, targets arm64 macOS 27.0, signs four apps and standalone executables ad hoc, checks dependencies, resources, SHA-256, archive extraction, manifest, Formula and tests. Symlink extraction targets are refused even with trailing slash or /. suffix. Compare files to both manifest and `packaging/public-files.txt`. Synthetic Float32 CAF recording tests exercise conversion, sample checks, completion and resume.

Check manifest schemas 1.0 and 2.0 against `--capabilities` per operation. [Integration tests](tests/MANUAL.md#integration-tests) mount and detach temporary disk images. Private responses and media checks are in `evidence/events`, `evidence/review` and `evidence/media`. Exclude them from Git and packages.

Keep the archive, `expanded/`, `verification.json`, `SHA256SUMS` and logs in `build/deliveries/<version>-<commit>/`. Never overwrite the same pair. Only success advances `build/dev-current`. This does not install, tag or publish.

## Release checks

After choosing a release commit, use `bash scripts/ci.sh "$(cat VERSION)"` and the [distribution guide](distribution/README.md). Numeric verification does not create tags. Check both existing tags and never repoint them. In a dedicated Homebrew and cache install the final bottle. Verify links, versions and commits for ten commands. Check `type -a`, installed files, taps, Formula and Cask search and `brew which-formula`. Record unavailable indexes. Never force links.

Record source commit and both archive and bottle hashes with [hardware results](tests/MANUAL.md). Repeat checks after any change. Only explicit owner acceptance permits [review-based acceptance](distribution/README.md#acceptance), recording outstanding hardware checks.

Audit paths, history, attachments, secrets, images, audio, private evidence and local settings. Compare packaged LICENSE and THIRD_PARTY_NOTICES.md in both archives to originals. Check external terms, GPL-3.0-or-later, anonymous corresponding source including build and installation scripts and the release link. Require explicit instructions for source publication, delivery and Formula updates.

For every official release starting at 1.3.0, complete the [private export review](distribution/README.md#export-review) with the numeric build and final bottle before the first external transfer, including source or drafts. Use the managed source push and publication commands, including on retry. Recheck current rules, verified bytes and corresponding source, then retain independent anonymous download results privately. No retroactive review, development build or ordinary CI requires a real decision.

Run `bash distribution/tests/release-builder.sh` and `bash distribution/tests/release.sh` offline. They cover isolation, the version boundary, a local source push, owner approvals, missing or altered decisions, interrupted publication and anonymous comparisons. CI also checks the raw archive and bottle for private material.

Starting in 1.4.0, package ten English help files and nine permission descriptions per OS language. `tests/test_language.sh` checks locale independence, rejected options and machine output. Run `bash tests/test_presentation.sh` independently to replay the display cases.
