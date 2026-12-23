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

During preview and again under lock, check numbered audio across the entire playlist, even on a normal start with a valid but empty checkpoint. Ignore unrelated filenames and non-audio sidecars. The exporter handles its own destination collisions individually. A recording checks the other step’s files even without a shared record. Use the recording sessions and order sheets for this playlist to detect numbered tracks even after a title edit. New order sheets include `playlist_id` (empty for albums). For older sheets without this field, require the entire ordered track ID sequence, including repeats, to match. These records cannot establish completion or compilation settings. If the old names can no longer be traced, start in a new empty folder. When a session precedes a shared checkpoint update, verify the digest, layout and actual album, album artist, compilation flag, track and disc of each staged or published recording against the original plan before accepting it.

Pending copies carry the original album name, album artist and track count. Compare these with the shared record and check the published file’s identity, SHA-256 and tags before recovery. Older journals without these fields also require matching file evidence. Changing preferences leaves the original settings intact.

When trimming, read original tags and supply FFmpeg with the same open file descriptor. Compare identity and SHA-256 before and after the cut, then recheck identity, size, modification time and change time immediately before publication. Reject a changed source. Check the original movie layout before trimming. For supported M4A files, ffprobe must independently read the new album, album artist, compilation flag, track position and total, and disc 1/1 before publication. Existing keyed movies with matching hashes can still contain stale values. Reject them without replacing files.

`.playlist.lock` serializes first naming and updates in the directory. The format 2 `.playlist-<ID>.json` includes the ordered plan signature, fixed compilation fields, filenames and SHA-256 by occurrence, and a checksum. It is distinct from the order report and pending `.playlist-<ID>.copies.json`. Foreign IDs, incompatible order or bounds, corrupt or legacy records and file swaps are not trusted. Check errors and start in an empty directory. Old M3U8 files cannot establish completion.

Only private staged data is tagged. The writer checks the container again and compares the resulting bytes before recording completion. Unsupported structures and required tag failures are errors. Existing and completed outputs are retained. Missing artwork alone is a warning. `playlist_count` and `playlist_ordinals` refer to verified completions. A partial or empty result does not imply full coverage.

[Operations](LIBRARY.md) · [Events](EVENTS.md) · [Acceptance](tests/MANUAL.md)

Use `--dry-run` on each producer to inspect eligibility without starting or updating the output. Review any existing completion state before trying a different plan. Keep the original work folder intact even when starting over.
