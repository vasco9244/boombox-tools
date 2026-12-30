# Internal 1.9.0-dev command line

[Issue #12](https://github.com/vasco9244/boombox-tools/issues/12) and the linked issues govern scope and acceptance. The released 1.4.0 formula, VERSION, ten launchers and regression pipeline remain available for comparison. This private evaluation has one entry point, boombox. It does not run old commands or parse their text. No public distribution or change to everyday installations.

## Order and verification

1. Test #48 independently, covering import (#17), selection and recording reuse (#46), device constraints (#49) and output (#38).
2. Hand the standalone CLI to Work. Evaluate real Music integration in a separate test library on an isolated Mac.
3. Build the #10 SwiftUI wrapper around the bundled CLI. Keep selection, conversion, verification and erasure in that CLI. Test the matching internal Cask and migration in isolated Homebrew under #47.

Requires Apple Silicon, macOS 27.3.1+, Swift, JXA, FFmpeg, yt-dlp for URLs and system SQLite. Build in a fresh directory. Only the fixture executable accepts synthetic Music responses. The tests check its identity first.

```sh
D=$(mktemp -d "$PWD/build/evaluation.XXXXXXXX")
bash scripts/build-evaluation.sh "$D/cli"
bash scripts/build-evaluation.sh "$D/fixture" --fixtures
B="$D/fixture/bin/boombox"
bash tests/evaluation.sh "$B" "$D/qa"
bash tests/evaluation-flac.sh "$B" "$D/qa"
bash tests/evaluation-reuse.sh "$B" "$D/qa"
bash tests/evaluation-scale.sh "$B" "$D/qa"
bash tests/evaluation-acceptance.sh "$B" "$D/acceptance"
bash tests/evaluation-migration.sh "$B" "$D/migration"
bash tests/evaluation-config-size.sh "$B" "$D/config-size"
bash tests/evaluation-album-tags.sh "$B" "$D/album-tags"
bash tests/evaluation-comments.sh "$B" "$D/comments"
bash tests/evaluation-url-comments.sh "$B" "$D/url-comments"
bash tests/evaluation-history.sh "$B" "$D/history"
for i in 68 69 70 71 72; do bash tests/evaluation-recheck.sh "$B" "$D/case$i" "$i"; done
bash tests/evaluation-bridge.sh "$D/cli" "$D/bridge"
bash tests/evaluation-image.sh "$B" "$D/qa" --scale
bash tests/evaluation-destinations.sh "$B" "$D/qa"
```

Only the last two tests mount fresh virtual exFAT images. The last one detaches a verified test image and mounts a second one with the same label during confirmation. It checks the backing file and mount. The fixture executable restricts replacement to the named disk image. Use the same qa directory in order and a fresh D for each full run. Run `bash scripts/evaluation-icon.sh "$PNG" "$D/icon"` on the approved original to extract the left artwork from a copy. Keep both original and generated resources outside source control.

## Examples for an isolated library

The regular CLI requests Music access. URL input communicates with external services. Actual imports register media. Only import takes file or folder input. Music owns the selection.

```sh
boombox --capabilities
boombox config
boombox config profile Radio '{"formats":["mp3"],"max_bitrate":192}'
boombox config default Radio
boombox import "./Purchased" --dry-run --format json
boombox tracks "Mix A" --format json
boombox tracks select --album-id "$ALBUM_ID" --items 1,3 --format json
boombox tracks info "Mix A" --items 1
boombox prepare "Mix A" --dry-run
boombox prepare --resume "$PREPARE_RUN_ID" --dry-run
boombox write "Mix A" --output "$DEST" --dry-run --events
boombox config media
boombox orphans "$MEDIA_FOLDER" --format json
```

* Names match exactly. Multiple names select albums only. Use one selector type. Use tracks select to retain the library, order, range and repeated positions. Reselect after changes.
* Preparation requires no profile. Direct capture starts Music playback after terminal confirmation. Samples do not count as verified recordings. Only interactive --trash can move orphan candidates.
* Specify an existing writable folder with --output. Errors never imply replacement. Audio passthrough may update output tags. Converted files require verification records. Profiles specify formats, preferred encoder, per-format limits, layout (album, artist or flat), and order (ascending, descending or shuffle). Pass the preview seed with --seed for the same shuffle.
* Full replacement erases previous data. No implicit SCR-B2. Select with --volume and type the exact label again at the terminal before erasure. EOF or no approval cancels. Cancellation after erasure cannot restore old contents. Do not evaluate on physical media. Replacement checks library references beyond the selection and previously recorded folder destinations, recording storage and unfinished work areas. These checks run again after confirmation. Unresolved conflicts prevent erasure.
* Use boombox-tools under XDG_CONFIG_HOME for settings and jobs, XDG_CACHE_HOME for recording index and work. Relative or missing roots fall back independently to ~/.config and ~/.cache. Reads preview old settings. Use config migrate or save settings to commit a validated migration. Changing storage does not move recordings.

## Standalone CLI checks (#50–#72)

* Reject overlap between the input and the registration directory. Fully decode registered audio before accepting a duplicate. All failures give failed, mixed successes and failures give partial. Both exit 1. Elapsed time includes the first item.
* Before migrating, config migrate checks all v1 profiles for unknown fields, types, codec and bitrate constraints, copy-only restrictions, limits and layout/order combinations. Invalid inputs remain untouched. Saving or exporting settings larger than 1 MiB after encoding is refused. Resolve any pending profile reviews before use.
* Reused album recordings take the current title, album, artist, album artist, track and disc on the output copy. Verification includes absence of optional fields. The recording cache stays intact.
* #68 Album exports and reused recordings both reflect current titles, album, artist, album artist, track and disc. New and existing files must also match cleared fields. Metadata changes alone do not re-encode audio. Conflicting files remain untouched. Playlist order and compilation rules still apply.
* #69 Legacy MP3 defaults to V0, including omitted quality. Plans report quality V0 and null bitrate_kbps. Saved outputs include the measured rate. V0 below a 320 kbps ceiling requires review after migration. Explicit fixed rates must be achievable. Compliant audio still passes through.
* #70 Settings files must be UTF-8 JSON within 1 MiB on input and output, including migration, import, export and edits.
* #71 #72 File, folder and URL imports add no management tags. Write preserves user comments including trailing spaces, line endings and exact legacy identifiers. There is no cleanup of earlier registrations.
* Local import history lives in the imports table in boombox-tools/cache.sqlite3 under XDG_CACHE_HOME (default ~/.cache). It holds only library ID, input kind, whole-file SHA-256 or site and video ID, Music persistent ID and registration time. Keep this database when clearing recordings from takes. Import works without the external recording drive. Dry runs leave history untouched.
* Retries verify the Music ID and registered audio. Confirmed deletion permits a new registration. Missing or damaged media, failed queries and database errors stop the affected import. Missing history, another Mac or older registrations can cause duplicates. No reconstruction is attempted. If history fails after registration, check Music before retrying.
* Invalid medium identifiers block settings updates. Folder output checks unselected library references before planning and before writing. A replaced folder gives output.changed. A changed medium during replacement gives media.changed.
* A shortened or emptied pinned selection gives selection.changed. Read-only subsets return selection_id only for an identical saved selection. Interruption after start returns one cancelled result and exit 130.
* Unverified index rows require review and leave new recording count and seconds unknown. Sample duration is capped by the selected range. Reused album takes receive current track metadata at output, verified without editing the cached take.

## 1.4.0 operation mapping

| Earlier operation | Evaluation CLI | Independent checks remaining |
|---|---|---|
| config | config | Recovery from interrupted migration |
| import-file / import-ytdlp | import | Live registration, permissions, external network |
| tracks / info | tracks / tracks info | Real library ambiguities and formats |
| orphans | orphans | Interactive moves only, recheck each item. No batch mode |
| export / record | prepare | Interrupted recording and restoring settings |
| convert / writesd | write | Hot swaps, resuming transfers and GUI approvals |

## Responses and pending checks

--format json returns one result. --events returns JSON Lines with one terminal result. Common fields are protocol_version, version, commit, command, run_id, sequence and type. Status and exit codes are ok (0), failed (arguments 2, other failures 1), partial (1), cancelled (130). Reasons include selection.ambiguous (choose a candidate), selection.changed (reselect), preparation.blocked (review), output.blocked (cannot save), media.changed (recheck) and media.approval_required (interactive confirmation). Check individual outcomes. Recording estimates count unique takes, use null for uncertainty and are distinct from entire operation time.

## Internal GUI

Apple Silicon, macOS 27.3.1 or later. Run `bash scripts/build-gui.sh "$NEW_ABSOLUTE_DIR" "$ICON_PNG"` with the approved icon source. Append --fixtures for the separate synthetic application. The normal app excludes the test driver. Run Contents/MacOS/boombox directly for command-line use. FFmpeg and yt-dlp remain external dependencies.

Preview a file, directory or URL before adding it to Music. Load collections, order albums or choose a single playlist and confirm. Checked positions limit operations. No checks means all tracks. Configure a profile and preview the destination before starting. Recording preparation is optional. Diagnostics never move files in the GUI. See the [translation guide](../TRANSLATING.md).

Live prepare and write accept --approval-events with --events on a pipe. Answer an approval in the same process with one JSON line containing its run_id, request_id, kind and answer. Recording and saving to a folder require separate yes answers. Erasure requires the exact UTF-8 volume name. Never persist replies. Cancellation may leave completed changes. Inspect config jobs, use prepare --resume or recheck the pinned selection and shuffle seed for a new output plan. Folder retries reuse verified files. Partial media are never appended to or erased automatically. Inspect before authorizing a new full replacement.

Keep the evaluation Cask in an isolated prefix. Check for existing command conflicts and update legacy scripts. Back up v1 settings before choosing Migrate. Only successful migration replaces the old format. Legacy recordings are not imported. Use the same isolated prefix for upgrade, reinstall and removal. Keep settings, cache, originals and outputs. To roll back, remove the evaluation app and verify the old command links and backed-up settings before restoring. Real hardware, network, notarization and public distribution need separate checks.

### Reselection and write previews

Restored rows show original occurrences. Sorting or repeated track IDs do not change which occurrences are checked. The GUI translates those occurrences to one-based positions within the pinned selection for details, preparation and writing.

After a target change, a detected disconnection or a mismatch between the requested and returned mode or destination, check the target and preview again. Click a track warning to inspect its cause. Results and resume retains warnings for the last 30 runs in this app session, separate from the CLI's persistent job records.

After building with `--fixtures`, run `bash tests/gui-review/check.sh "$FIXTURE_BUILD" "$NEW_ABSOLUTE_DIR"` from the repository root. Supply the build directory containing the synthetic app and a new absolute test path. The probe exercises history, row selection, Start and warnings inside its own window at standard display settings. Selection and output use the bundled synthetic CLI. Plan faults and warnings use scripted responses. Run `tests/gui.sh` separately for virtual media integration.
