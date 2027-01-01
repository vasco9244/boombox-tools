# Boombox Tools 1.9.1-dev · internal evaluation

[日本語](README.ja.md) · [1.9.0 archive](README-190.md)

For 1.9.1-dev and later, use [test selection](../tests/MANUAL.md#test-selection) to choose among the procedures below. The public 1.4.0 hardware procedure is separate.

Use an Apple Silicon test Mac running macOS 27.3.1 or later. Keep the public 1.4 installation separate. The app runs only its bundled CLI. Its six commands are config, import, tracks, prepare, write and orphans. CLI output stays in English. See [#79](https://github.com/vasco9244/boombox-tools/issues/79) and [#80](https://github.com/vasco9244/boombox-tools/issues/80).

## Set up and write

On first launch select an existing writable folder. Cancelling leaves setup unfinished. You can add a player then or in Settings, where you can also change language, recording storage and the default folder. Import to Music or go straight to selection, pin a selection and open Write to Media. Reopening brings the same window back. Recording is part of writing. CLI prepare remains optional.

Changing the checkboxes asks the bundled CLI to refresh the count, playing time and recording plan for those positions. Clear all checks to include every track. After an interruption, check the guidance and counts in the result. Changing languages does not repeat the operation. Technical details retain the original code and English message.

Use the installed evaluation CLI or the absolute path inside the app. Replace the examples with your own **test** folders and playlist.

```sh
boombox config output "/Volumes/Test/Player"
boombox config show
boombox config profile Portable mp3,aac aac album ascending
boombox config profile Lossless flac - artist descending
boombox config default Portable
boombox write Mix --dry-run
boombox write Mix
boombox write Mix --output "/Volumes/Test/Another"
```

Use mp3, aac, alac or flac. The only supported format is the automatic target when just one is selected. With multiple formats select one eligible target. Supported streams retain their encoding even when tags change. Limits and quality settings from earlier versions are retired. Layouts are album, artist or flat. Orders are ascending, descending or shuffle. Shuffle uses flat layout. To repeat its preview order use the returned seed with --seed.

An empty folder needs no erase approval. New arrivals are protected on that path. For a nonempty folder, check the full path and choose **add**, **empty** or **cancel** once. **Empty permanently deletes everything inside that folder at removal time, including later additions, changes, hidden files and subfolders.** Add reuses verified tracks and stops at conflicts. Cancellation, end of approval input and preparation failures do not authorize deletion. Recording requires separate consent.

Settings use settings.json under the CLI configuration directory. Saving a folder does not require a player and performs no write job. A one-time override leaves the default intact. Keep output separate from sources, cache, settings and work. No migration step. Only a positively recognized obsolete config.json can be cleaned up when saving settings. Queries and previews do not clean up files. Preserve unrecognized files and check disconnected storage before trying again.

The exact, case-sensitive source name `.DS_Store` is reserved regardless of content. `.DS_Store.mp3` remains eligible. A `._` prefix alone does not exclude a file. The CLI checks the AppleDouble structure. Destination removal is independent of type. The folder itself, parents, siblings, external link targets and other mounts are outside this operation. Choose a dedicated subfolder away from system and source areas. The same rules apply to mounted NAS, SD and USB. No formatting. On disconnection or replacement, check actual results and preview again. Regenerated metadata after removal stays in place.

The [write plan schema](write-plan.schema.json) covers `--dry-run --format json` and event plans. Pass `--plan-id ID` to require the same previewed folder identity, selection and settings. An ID never authorizes removal. With `--events --approval-events`, reply to `choice` only when `choice_required` is true with `add` or `empty`. Reply separately to `record` with `yes`. Send one JSON line with `run_id`, `request_id`, `kind` and `answer` to that process. Send `cancel` to decline. `deleted` and `deleted_paths` report actual removals. `written`, `verified` and `unconfirmed` count tracks.

## Local regression

Run `bash tests/evaluation-erase.sh "$CLI" "$LOG" "$DEST"` in fresh local and virtual exFAT directories. Verify continued execution through changes before and after the reply, rejection of folder replacement and actual partial results.

Run `bash tests/evaluation-appledouble.sh "$CLI" "$NEW_DIR"` for add, cancel and removal. With the isolated synthetic Mix run `bash tests/evaluation-scope.sh "$CLI" "$LOG" "$DEST" "$FINDER_SAMPLE" "$SIDECAR"` for empty/nonempty destinations, EOF, regeneration and sibling protection. Supply new absolute paths for each test.

Follow [the launcher guide](../tests/launcher/README.md). Run tests/evaluation-folders.sh with an absolute synthetic CLI and new directory, tests/gui.sh with the synthetic app and another new directory, and tests/evaluation-cask.sh with the normal and synthetic build directories and a fresh output directory. Use dedicated dependencies. See the archive for the CLI event protocol and independent Cask checks. The old volume registration, fixed quality, migration and separate GUI preparation tests apply only to 1.9.0.

Run `bash tests/evaluation-managed.sh "$CLI" "$NEW_DIR" "$NEW_OUTPUT" "$FINDER_SAMPLE"` with fresh directories and a synthetic Finder `.DS_Store` sample to check selection and actual outputs.

### Capacity and final verification

Choose the profile first. After recording and conversion the terminal shows track count, duration and exact bytes. Enter `use` for the candidate, a different directory or `cancel`. The candidate can be offline during preparation.

`write Mix --stage --dry-run` is read-only. Run `write Mix --stage` to prepare files. Use the `prepared_id` from the ready event or result in `write --prepared ID --output DIRECTORY --dry-run`. Drop the dry-run flag to proceed. After a capacity stop use the same ID with a different folder and a new plan and consent. Verified completion removes staging files. To release an unused prepared set use `write --prepared ID --discard` under the same settings. Changes invalidate reuse.

`file_bytes` is the sum before choosing storage. Round each new file up to the destination allocation unit and reserve room for folders and sidecars. Adding all verified files requires zero bytes. Before replacing, subtract the full requirement from total volume capacity. A negative balance prevents erasure. **If measured free space is insufficient or unknown after erasure, no tracks are written. Deleted contents cannot be restored.** In `capacity_phase`, before_erase compares total size, after_erase and before_write compare measured free space. Unknown is distinct from zero.

Only tracks passing the final readback count as verified. Inspect unconfirmed files and job history before retrying. Protect existing outputs first.

With the fixture CLI and new directories, run `tests/evaluation-reserved.sh CLI ROOT FINDER_SAMPLE` in Bash. In isolated Mix and Record environments run `tests/evaluation-capacity.sh CLI LOG OUTPUT UNIT_BYTES` and `tests/evaluation-readback.sh CLI ROOT`. Check real 4 KiB and 32 KiB allocations. Limit free space only on a disposable virtual disk and verify the exact deletion count. Run tests/evaluation-ready.sh CLI LOG NEW_DIRECTORY on the synthetic Mix.

One-time and saved paths can contain combining marks. The GUI also passes the original UTF-8 spelling. The CLI checks it against the directory opened from the argument, then binds the plan and checks again at execution. Compile `tests/evaluation-target.swift` with `gui/Companion.swift` and run it with the absolute fixture CLI and a fresh directory in a Mix and Player environment.

### Prepared files and results

Check reuse without a folder with `write --prepared ID --stage --dry-run`. Read `can_retry` and `next_action` before retrying. Replan after changing either folder or cancelling. Discard the affected set when changing tracks, order or the active device. At GUI exit and after a crash on next startup the CLI cleans only identified GUI staging files. Separate terminal preparations and recordings survive. Inspect leftovers when `cleanup_pending` is positive.

Verified recordings are reused even with the legacy `--rerecord` flag. Only a missing or demonstrably damaged recording requires fresh consent. Index inconsistencies require review. Replacement staging files at the expected location are usable if their SHA-256 matches. Files of uncertain ownership are retained. For `next_action=recheck`, restore access and check the same ID. For `prepare`, stage the entire selection again and confirm a fresh destination plan.

New, existing and conflicting files describe plans. Results and `config jobs` count writes and verified readbacks independently. Unconfirmed tracks may or may not remain. Preview again to check.
