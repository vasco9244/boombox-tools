[English](SD-CARD.md) / [日本語](SD-CARD.ja.md)

# Prepare audio and removable media

## Conversion

Use a new, searchable, writable working directory. Even a preview creates a private temporary workspace. Scan recursively from the current directory, excluding hidden entries, links and top-level converted/ regardless of case. Keep previous results. Emptying a folder can destroy needed sessions or finished audio. Plan different settings in separate directories.

```bash
boombox-convert --dry-run --format mp3
boombox-convert --format mp3
(cd ./converted && boombox-writesd --dry-run --format mp3)
```

| Input | MP3 target | AAC target |
| --- | --- | --- |
| ALAC in M4A or FLAC | VBR V0 by default | AAC-LC M4A, target 256 kbps |
| AAC in M4A | VBR V0 by default | Unchanged M4A |
| MP3 | Unchanged MP3 when eligible | Excluded |

For lossless output use `--format alac` or `--format flac`. Preserve rate, bit depth and channels within limits. Compare decoded audio for unchanged lossless parameters. MP3 and AAC are never promoted to lossless. Use `--passthrough aac,mp3` when the player also supports these formats. `--copy-only` forbids conversion. Choose stereo explicitly for a compatible mix or exclude multichannel tracks. Check [profile constraints](CLI-SPEC.md#personal-settings).

Average AAC rate depends on music and channel count. Retain 44.1 and 48 kHz for compatible sources. If conversion needs another rate, choose a supported one within the input and device limits. Do not confuse the encoder target with a transfer ceiling. Existing MP3 outside limits may require a permitted re-encode. Unknown or excessive AAC rate under a cap excludes an unchanged AAC. A completed encode that cannot pass transfer checks fails.

Output mirrors relative directories under `converted/`. Same basenames in separate folders remain distinct. Existing regular destinations are skipped without revalidation. Two inputs mapping to one new name conflict, even with different extensions. Avoid aliases, links and unsupported filesystem names. Keep inputs stationary through staging, decoding, peak retries and exclusive save. A replaced file or parent, nonregular target, read failure or collision cannot authorize overwrite. Check failed items before repeating. Preview cannot guarantee the final encode or free space at save time. Conversion skips top-level `converted/`, hidden items and links. Check for old output under `work/` in the preview. It is eligible input.

The final `SUMMARY` counts `SAVED`, `EXISTING`, `EXCLUDED`, `FAILED` and `PENDING` tracks across the tree. If a track was interrupted, check `INTERRUPTED` separately.

### Peak checks

Check packet boundaries and declared M4A data extents through the last fragment. Decode lossy output end to end with FFmpeg mp3float or aac. In normal or verbose output, `over` shows the number of samples whose absolute value exceeds 1 and the total across all channels. This is a decoded sample test, not a true-peak or loudness guarantee. Original passthrough files get warnings only and remain byte-identical.

For new encodes with overshoots, re-encode from source using the same attenuation on all channels and successive margins of 0.1, 0.3 and 0.5 dB. Stop after four attempts including the initial encode. Empty or nonfinite data, decoder errors, changed length or unexpected silence prevent save. AAC frame counts, playback extent and decoded samples must agree. Compare to source count when rates match. For rate conversion allow only floor or ceiling of the scaled length. Other tracks can continue. Any failure produces exit 1. Use verbose output to diagnose a track. Exclusion due to known incompatibility is distinct from failed verification.

## Prepare a write

From inside converted/, run `boombox-writesd --dry-run` with the matching profile and selection. The writer walks the actual tree, including any old work/, previous results, converted/ and matching originals below the chosen directory. It ignores conversion history and performs no transcoding. Selecting the parent can mix sources. Check actual file count and exclusion breakdown. If none qualify it identifies the medium but exits 1 without inspecting or erasing its contents. Verify the source and limits before retrying.

Ascending (default) or descending (`--descending`) keeps folders. `--shuffle` mixes all selected files once, flattens them to the volume root and prefixes sequence numbers such as `001 Song.mp3`. Distinct names may exceed the device limits once prefixed. A new run can shuffle differently. Player sorting and support for formats, folder depth and indexing vary.

Use dedicated removable media. Back up elsewhere first. Confirm volume name, identifiers, source, target, order, space and count. Non-audio user files require a registered matching profile. Run `boombox-config --register NAME` and type REGISTER after checking it. Registration has no erase effect. A stale identity stops the operation. Check free space and device allocation unit, per-file cluster rounding, overhead and reserves. A temporary disk image of the matching type (FAT, exFAT, HFS+ or APFS) tests the post-erase namespace including file versus directory and case collisions. A removable old directory can give way to a file. Kept directories and aliases cannot.

**Every actual write deletes user data including hidden entries.** The real top-level system directories `.Spotlight-V100`, `.Trashes`, `.fseventsd`, `.TemporaryItems` and `.DocumentRevisions-V100` and their contents are preserved. Do not use a medium containing the only copy of anything. To proceed without `--dry-run`, type the exact displayed label (default `SCR-B2`) and Return. Return alone or a wrong label cancels. Approval cannot be piped. Preview does not authorize execution.

Before erasure the command rechecks the medium, old entries, capacity and sources. A changed or disconnected medium, unreadable input or failed cleanup stops the copy. Do not change sources or volumes during checks. Each copy checks the planned path and contents. After interruption inspect the reported removals, verified copies and the medium itself. Removed files cannot be rolled back. Do not assume an interrupted copy is complete. Preserve the sources and use a fresh preview. Eject normally after verifying results.

### AppleDouble sidecar files (`._*`) on exFAT and FAT

When writing to non-Apple filesystems such as exFAT or FAT32, macOS automatically creates hidden AppleDouble metadata files (`._<filename>`) to store extended attributes such as `com.apple.provenance`. By default, Boombox Tools leaves these files as created by macOS and does not alter OS extended-attribute or protection settings. Opening the volume again in Finder can also regenerate them.

If a target player lists files solely by extension and misreads or skips `._*` entries, evaluate an opt-in cleanup option per device profile after confirming the behavior on the actual hardware. Any future cleanup must stay limited to verified AppleDouble sidecars created for audio files written by the current run, leaving user-created `._*` files untouched.

### Compare a plan with your settings

Run inside the intended input tree. Substitute a saved profile and the exact label of your dedicated test medium. The profile must already match that device. Use the same options for the approved operation. This example only previews.

```bash
boombox-writesd --dry-run --profile Radio --volume MUSIC --ascending
boombox-writesd --events --dry-run --profile Radio --volume MUSIC --ascending
```

With a built-in profile you can preview `boombox-convert --dry-run --format aac` and check which sources would be excluded. To compare an alternate order use `--descending` or `--shuffle` in place of `--ascending`. A new shuffle can generate a new plan. Approval always applies to the current operation.
