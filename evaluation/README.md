# Boombox Tools 1.9.1-dev · internal evaluation

[日本語](README.ja.md) · [1.9.0 archive](README-190.md)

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

Every run offers **add**, **empty** and **cancel**, including an empty folder. Add retains unrelated files and reuses verified matches. A conflict blocks adding. Empty removes existing contents including unrelated documents and subfolders within the chosen folder, then writes all positions. It preserves the folder, siblings, external link targets and reserved system entries. Check the full path, counts, examples and conversion reasons first. The same choices apply to a mounted NAS, SD or USB. No formatting. Recording requires a separate yes. A changed plan requires fresh confirmation. If files or storage change, stop, inspect partial results and preview again. Removed files cannot be recovered by this program. Avoid concurrent edits.

Settings use settings.json under the CLI configuration directory. Saving a folder does not require a player and performs no write job. A one-time override leaves the default intact. Keep output separate from sources, cache, settings and work. No migration step. Only a positively recognized obsolete config.json can be cleaned up when saving settings. Queries and previews do not clean up files. Preserve unrecognized files and check disconnected storage before trying again.

The CLI checks regular files by name and structure. It excludes recognized AppleDouble (`._` header and entry layout) and Finder `.DS_Store` files (Bud1 allocator and DSDB index) from selections, output and removal counts and lists. A PDF with its sidecar counts once. Add keeps metadata. Empty removes it without separate confirmation and records actual removals in `managed_deleted_paths`. Metadata alone cannot start a write. Unrecognized files and user data inside hidden folders remain protected. Choose a subfolder if the volume root contains system service directories.

Changes confined to recognized metadata may change its parent timestamp. Metadata created on the destination is distinct from transferred audio. The plan binds the contents of files scheduled for removal to the choice using SHA-256. Link targets are never traversed. Empty checks the data again on confirmation, after staging and immediately before each removal. If verification fails, inspect the folder and approve a fresh plan. Large folders can take time to read. Pause other writers, including sync tools. Checking and deleting are separate filesystem operations.

## Local regression

Run `bash tests/evaluation-erase.sh "$CLI" "$NEW_DIR"` with an isolated synthetic CLI and a fresh absolute path. To repeat on a newly created virtual exFAT disk, supply a third argument naming a new subfolder there. Keep the logs on the Mac. Check both approval phases, unchanged timestamps, plan renewal, interruption and the unchanged control.

Run `bash tests/evaluation-appledouble.sh "$CLI" "$NEW_DIR"` with absolute paths to the synthetic CLI and a new directory. Check the breakdown and the exact scope of cancel, add and empty with regular files, malformed headers and a link. On a fresh virtual exFAT volume, also compare the PDF and audio metadata counts in both GUI languages and verify sibling files remain intact.

Follow [the launcher guide](../tests/launcher/README.md). Run tests/evaluation-folders.sh with an absolute synthetic CLI and new directory, tests/gui.sh with the synthetic app and another new directory, and tests/evaluation-cask.sh with the normal and synthetic build directories and a fresh output directory. Use dedicated dependencies. See the archive for the CLI event protocol and independent Cask checks. The old volume registration, fixed quality, migration and separate GUI preparation tests apply only to 1.9.0.

Run `bash tests/evaluation-managed.sh "$CLI" "$NEW_DIR" "$NEW_OUTPUT" "$FINDER_SAMPLE"` with fresh directories and a synthetic Finder `.DS_Store` sample to check selection and actual outputs.
