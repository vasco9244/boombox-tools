[English](PLAYLIST-SPEC.md) / [日本語](PLAYLIST-SPEC.ja.md)

# Playlist output and recovery

### Take a playlist with you as one album

In a fresh directory, run either producer first.

```bash
boombox-config --playlist-album-artist "DJ Mix"
boombox-export --playlist "Mix"
boombox-record --playlist "Mix"
```

The playlist title becomes the album. The chosen compiler (default `Various Artists`) becomes album artist. Each file is marked as a compilation, disc 1 of 1 and its position out of the original count. Track artists, titles and artwork stay with each track. Original files stay untouched. Tagging does not re-encode audio. Keep the same directory and hidden state for the second step. Names stay fixed for this job. Use a fresh destination for changed order or playback bounds. No M3U8 is generated or updated. Existing lists are left alone.

## Selection and playback

Select by name or persistent playlist ID. Normal export and recording use Music library items in order. A repeated song occupies distinct positions. Skips, failures, out-of-range and unfinished songs leave gaps. With `--collection-folder` the collection directory is the state boundary. Album selection, shuffle and device layout are independent. Dry runs do not write. Samples never count as completed tracks.

Before playback compare start, end and full duration rounded to the nearest millisecond. Zero end means the track end. A shifted time window with the same duration still fails. Missing or inconsistent values stop before Play. Leave originals and Music settings intact. Keep format 3 recording sessions, pending audio and verification records together.

## Saving and failure

Preview checks for another playlist's state and orphaned copy records without creating a folder or lock. If the original playlist state is missing during recording recovery, restore the matching record from backup or use a new empty folder. Never substitute a different playlist's record.

M4A files with unsupported metadata layouts, including `mdta`, cannot be saved as compilation tracks. The operation reports an error and keeps the original intact.

Before trimming an iTunes M4A, read the original `mdir/ilst`. Preserve unrelated items, including repeated free-form `----` entries, byte for byte. Apply the prepared cover and the five compilation fields separately. Refuse an unsupported layout or a failed rewrite before publishing the track.

Recheck every completion and published pending copy, including exports and other recording ranges, before resuming. Check again under the recording and playlist locks before saving any state. A sample alone in an otherwise unused folder may start a compilation on resume. A missing shared record alongside numbered tracks cannot. An unverified destination must remain untouched.

During preview and again under lock, check numbered audio across the entire playlist, even on a normal start with a valid but empty checkpoint. Ignore unrelated filenames and non-audio sidecars. On a first export, an unrelated filename collision affects only that track. On continuation, an unverified numbered file stops the whole operation before any new tracks are saved, even if that filename is a planned copy destination. A recording checks the other step’s files even without a shared record. Use the recording sessions and order sheets for this playlist to detect numbered tracks even after a title edit. New order sheets include `playlist_id` (empty for albums). Stop if the playlist ID field or matching session source kind is missing. Track order cannot establish ownership. These records cannot establish completion or compilation settings. If the old names can no longer be traced, start in a new empty folder. When a session precedes a shared checkpoint update, verify the digest, layout and actual album, album artist, compilation flag, track and disc of each staged or published recording against the original plan before accepting it.

When an export can fill a gap, both preview and execution skip verified copies with the same ordinal and filename (`skip` / `skipped`, `output.exists`). A repeated export with no new copies still reports name conflicts.

Pending copies carry the original album name, album artist and track count. Compare these with the shared record and check the published file’s identity, SHA-256 and tags before recovery. Refuse pending journals without `compilation`. Use a different empty folder. Changing preferences leaves the original settings intact.

For a range export, the metadata reader and FFmpeg use the same private, read-only snapshot. Allow space in the temporary directory for one original track. The exporter compares the original file’s identity, size, modification time and SHA-256 before and after the cut. It rechecks the file before saving. Check the original through its open descriptor. A change to ctime alone is harmless. Unlink the private snapshot before writing bytes so its storage is released when the last descriptor closes. A replacement, a changed modification time or a different digest prevents publication.

Check the original movie layout before trimming. For supported M4A and MP3 files, ffprobe must independently read the album, album artist, compilation flag, track position and total, and disc 1/1 before publication and on recovery. In ID3v2.3 and ID3v2.4, write a single native frame for each required field. Remove competing user-defined fields such as `TXXX:TCMP` and `TXXX:compilation`. Preserve unrelated user-defined fields. If a previous completion contains conflicting tags, keep the file and stop even when its hash matches. Restore a consistent backup or export to a new empty folder.

For each newly encoded MP3, including device-constrained re-encoding, normalize the encoder's compilation fields in its temporary ID3v2.3 tag before the peak check. Store one `TCMP=1` for unambiguous affirmative values (`1`, `yes`, `true`, ignoring case). Leave absent flags absent. Inactive, invalid or conflicting values produce one `TCMP=0`. Preserve unrelated frames and audio. Do not edit passthrough files.

Playlist export sets a single native flag (`cpil` for full and trimmed ALAC/AAC, `COMPILATION=1` for FLAC). Remove equivalent free-form iTunes items and Vorbis comments, matching `TCMP` and `compilation` without regard to case or surrounding whitespace. Keep unrelated items. Before resuming, inspect the saved tags even when the receipt hash matches. Reject conflicts without editing earlier outputs or receipts. Reject even equal aliases on completed playlist MP3 and FLAC tracks. Keep records and audio unchanged and use a different empty folder.

For ordinary MP3 re-encoding, read all ID3v2.3/v2.4 `TCMP` frames and equivalent `TXXX` entries from the frozen source before FFmpeg can collapse them. Use the same key and value rules for every encoding attempt. A negative or invalid value takes precedence over any positive value in either order.

For tag-wide ID3v2.3 unsynchronisation, remove inserted bytes on the private encoder input and pad the tag to keep the audio offset unchanged. Probe the cover index again because escaped text before a picture can hide the image stream. Verification is independent of tag restoration. For every ID3v2.3 encoding attempt, including empty tags and tags without unsynchronisation, compare the selected picture bytes (APIC), decoded title (TIT2) and artist (TPE1) separately, including the absence of each field. Never save or report a verified artifact on mismatch. Skip these changes on passthrough copies.

During ID3v2.3 MP3 re-encoding, stream selection and pre-save APIC verification share one rule. Pick the first supported front cover (type 3, JPEG/PNG/WebP). Allow type 0 only for a single embedded picture. Include back covers and unsupported formats in the count. Require exactly one byte-identical front cover if selected, otherwise no picture. Reject missing, substituted or additional pictures before saving, with or without unsynchronisation.

`.playlist.lock` serializes first naming and updates in the directory. The format 2 `.playlist-<ID>.json` includes the ordered plan signature, fixed compilation fields, filenames and SHA-256 by occurrence, and a checksum. It is distinct from the order report and pending `.playlist-<ID>.copies.json`. Foreign IDs, incompatible order or bounds, corrupt or legacy records and file swaps are not trusted. Check errors and start in an empty directory. Old M3U8 files cannot establish completion.

Only private staged data is tagged. The writer checks the container again and compares the resulting bytes before recording completion. Unsupported structures and required tag failures are errors. Existing and completed outputs are retained. Missing artwork alone is a warning. `playlist_count` and `playlist_ordinals` refer to verified completions. A partial or empty result does not imply full coverage.

[Operations](LIBRARY.md) · [Events](EVENTS.md) · [Acceptance](tests/MANUAL.md)

Use `--dry-run` on each producer to inspect eligibility without starting or updating the output. Review any existing completion state before trying a different plan. Keep the original work folder intact even when starting over.
