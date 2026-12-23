[English](BUILD-SPEC.md) / [日本語](BUILD-SPEC.ja.md)

# Build and verification

[VERSION](VERSION) contains `1.3.0`. Development builds report `1.3.0-dev`. The ten commands ship together.

## Build host

Use a clean committed checkout on Apple Silicon with macOS and SDK 27 or later, development tools, Git, jq, FFmpeg, ffprobe and yt-dlp. `src/` contains native processing and application integration. `packaging/` contains launchers, card operations and package layout. `distribution/` contains delivery tools.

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
