[English](LIBRARY.md) / [日本語](LIBRARY.ja.md)

# Music library operations

Use Music for CD import, metadata and playlists. Select the library explicitly in Music and check [permissions](ENVIRONMENT.md). Work only with authorized material. Keep independent backups.

## Register local files

```bash
boombox-import-file --dry-run --playlist "Imported"
boombox-import-file --playlist "Imported"
```

The current directory is the input. No file argument. The command visits supported files in filename order without hidden files, links or subdirectories. A preview does not register anything. Originals remain unchanged. Keep the library and destination available. Existing tags and pictures are carried where possible.

- AAC or ALAC in M4A and AAC video soundtracks are remuxed without recompression. Only the audio is taken from video.
- FLAC, Opus, AC-3 and other supported streams are analyzed. Supported integer audio becomes 16- or 24-bit ALAC. Floating audio becomes 24-bit ALAC with common attenuation only if necessary.
- MP3, 16/24-bit integer WAV (little endian) and AIFF (big endian) get tags on the registration copy without audio recompression.
- 5.1 ALAC uses an MP4 extension for Music registration while retaining six channels. Music may identify it as MPEG-4 video. Export returns the audio as numbered M4A.

A content marker is appended to the copy’s comment. Keep it to support duplicate checks. Editing the original can produce a new identity. When importing again after removal, specify the original ordinary playlist. Only after confirming new membership can matching superseded entries in that list be removed. A new track goes to the end. Existing membership keeps its position. Changed, hard-linked or potentially referenced registration copies are retained on error. Check actual library membership, file location and playlist separately. Local success cannot establish cloud propagation.

## Select and extract

```bash
boombox-info
boombox-tracks --album "Album"
boombox-tracks --playlist "Mix"
boombox-tracks --format tsv --playlist "Mix" > tracks.tsv
boombox-export --dry-run --playlist "Mix"
```

Select a single Music track before info. The text table wraps long titles, shows order, playback time, original rate, depth, sample type and action. The totals are full duration and time for recordable portions only. Unknown fields are independent. A decoder’s floating representation, output device or lossless category cannot establish source depth. TSV includes IDs and reasons. Unknown JSON fields can be null. No playback is needed to list tracks.

Use `--list` for candidates or select by persistent ID. The displayed list count precedes reconciliation. Same-name selections need an explicit candidate or ID outside a terminal. Playlists retain library order and repeated IDs. Album checks compare the selected library ID with current Music membership and metadata including compilation, disc, track and location. Confirmed absent IDs alone can be omitted. Uncertain membership, failed queries or extra tracks stop the job. Within an album sort disc then track. If all disc numbers are absent, use track number. Missing tracks, mixed set and unset discs and real duplicate positions stop.

Put options before a name. Provide a trailing destination or `--output PATH` once. Without a destination files go directly in the current directory. To group collections use

```bash
boombox-export --collection-folder --output "$parent" --album-id "$album_id"
boombox-record --collection-folder --output "$parent" --album-id "$album_id"
```

Choose the same parent and grouping each time. Check the printed directory. Separators and Unicode line breaks are made safe in filenames. New output never clears previous work. Keep numbered songs with playlist-order-*.json, export-log-*.tsv and any per-track trim logs. When a partial playlist still has tracks to export, verified copies with the same names are skipped. Repeating an export with no new copies still reports name conflicts. On the first export, unrelated name conflicts fail individually. During a playlist continuation, an unmatched numbered track stops the export before any new copies. Whole files are copied when no range is set. FFmpeg stream-copy trims configured ranges at packet boundaries, without silence detection. Empty output and unsupported trims fail. FLAC is supported whole only. Protected and .movpkg files are skipped. Missing pictures are sought on the same track. JPEG remains intact and PNG/WebP become JPEG on white. A warning alone keeps audio. Changed staged files cannot become completed outputs. Repeat in a fresh directory if a cover needs repair.

### Take a playlist with you as one album

In a fresh directory, run either producer first.

```bash
boombox-config --playlist-album-artist "DJ Mix"
boombox-export --playlist "Mix"
boombox-record --playlist "Mix"
```

The playlist title becomes the album. The chosen compiler (default `Various Artists`) becomes album artist. Each file is marked as a compilation, disc 1 of 1 and its position out of the original count. Track artists, titles and artwork stay with each track. Original files stay untouched. Tagging does not re-encode audio. Keep the same directory and hidden state for the second step. Names stay fixed for this job. Use a fresh destination for changed order or playback bounds. No M3U8 is generated or updated. Existing lists are left alone.

Playlist MP3 exports contain one `TCMP=1` compilation flag. Conflicting flags on earlier exports stop continuation and leave those files untouched. The converter copies eligible MP3s byte for byte. If device limits require MP3 re-encoding, the playlist flag is still stored as a single `TCMP=1`.

Playlist exports of M4A and FLAC also replace old compilation flags. If a previous export has conflicting flags, keep the existing files and use a separate empty folder. For an ordinary MP3 that needs re-encoding, conflicting flags count as off, in either order. An absent flag stays absent.

When device limits require MP3 re-encoding, the converter checks the ID3v2.3 title and artist separately before saving, with or without unsynchronisation. Either or both fields can be absent in the input. The converter reverses unsynchronisation only on its temporary copy. If the check fails, it reports an error and leaves the track unsaved. The input MP3 and any existing output stay unchanged.

When re-encoding MP3, the converter picks the first JPEG, PNG or WebP explicitly marked as the front cover. It uses an “Other” picture only if it is the sole embedded picture. It skips back covers. For ID3v2.3, it compares the entire selected image with the encoded front cover. If the input has no picture or none qualifies, the output must contain no pictures. Passthrough copies preserve the entire file, including all images.

Allow temporary space for one full source track when trimming. Avoid editing or replacing the source. The tag reader and FFmpeg share a private copy. A change to attributes alone triggers a content check. A replacement or a change to the audio file’s bytes or modification time stops that track from being saved. Keep order sheets and sessions so that earlier filenames can be checked after title edits. Keep `.playlist-<ID>.json` with its audio, even after a sample. If a numbered track cannot be matched to its record, restore the matching audio and records together or start in an empty folder.

See [verified occurrences and recovery](PLAYLIST-SPEC.md).

## Record playback

If a run stops, read the final summary even in quiet mode. Keep the audio, hidden work directory, log and session together. After addressing the cause, use `boombox-record --dry-run --resume "$session"` to preview the remaining tracks. This preview cannot guarantee that playback bounds or audio will be valid at recording time. Use the original input mode with `--resume` for full tracks. To repeat a sample, run the original `--test` or `--seconds` command again. A failed sample never counts as a completed track.

If direct recording stops, check the numbered capture section in `record-details-*.log` and the corresponding TSV row. A gap larger than two frames in either direction stops the take. Frames received without a timestamp count towards the next expected position. A gap entirely outside the timestamped interval may be undetectable. The log alone cannot identify the device or application responsible.

```bash
boombox-record --devices
boombox-record --dry-run --playlist "Mix"
boombox-record --test --playlist "Mix"
boombox-record --playlist "Mix"
boombox-record --dry-run --resume "$session"
boombox-record --resume "$session"
```

Use eligible tracks identified by library protection, .m4p or confirmed local protected .movpkg. Unknown package protection is skipped. Check direct capture first. It targets Music alone. Select `--blackhole` or `--device NAME` for a virtual input. Silence other applications. With `--soundsource` manually route only Music to BlackHole and undo that routing afterwards. Avoid operating Music during recording. Use low volume for listening checks.

`--test` records about ten seconds of one eligible track. `--from N` preserves original numbering. `--limit N` caps eligible tracks and `--seconds N` creates short samples. Before Play compare start, stop and total in milliseconds. Zero end means track end. A failed check stops that song. Only out-of-range audio is attenuated across all channels. Full ALAC sample verification precedes completion. A collision stops recording. Check peak, gain and verification in the detailed log.

Full recordings go directly in the output directory. Samples and unfinished audio stay in hidden work folders. Preserve record-log-*.tsv, record-details-*.log, `record-session-<ID>.json`, output files and hidden records. Use the exact format 3 session path above. Other formats are refused. Resume verifies completed tracks and pending saves before recording the remainder. Samples need full recording. Ctrl+C requests a stop. Wait for capture teardown and settings restoration. A restoration failure is reported even when files are safe. Check routing and Music settings before retrying.

## Import video audio

```bash
boombox-import-ytdlp --dry-run "$url"
boombox-import-ytdlp --playlist "Videos" "$url"
boombox-import-ytdlp --best --title "Title" --artist "Artist" --album "Videos" "$url"
```

Supply one supported URL. Check rights, site terms and connectivity. Preview can fetch metadata. Use `--cookies-from-browser safari` only when intended. Browser profiles and yt-dlp configuration can affect access. Never share cookies, signed URLs or raw logs. Normal mode seeks audio-only AAC with known bitrate and no reported DRM, preferring higher bitrate. No qualifying AAC stops the request. `--best` permits the alternate best-audio path. Check the actual audio result and registration separately.

Default metadata uses the trimmed title and uploader or channel when available. Override fields explicitly. Both modes favor undecorated thumbnails. Symmetric uniform bands are removed conservatively, including nested borders. Choose the largest effective centered square without scaling up. Uncertain borders or artwork resembling a play button can limit results. Verify embedded images. Repeated URL imports rely on the stored marker. Use the same standard playlist when re-registering. Never remove comments needed for matching.

## Check library references

```bash
boombox-orphans "$media"
```

Provide the actual media directory. Only this library and its playlists are checked. Full logs are private. Review other libraries and backups before any optional `--trash` operation. See [diagnosis, cancellation and recovery](ORPHANS-SPEC.md).

### Check the chosen collection and medium

For duplicate names, use `boombox-tracks --list` and pass `--playlist-id ID` or `--album-id ID` to both producers. Confirm the order first. A successful title match alone cannot establish album membership. To deliver AAC use `boombox-convert --dry-run --aac` before actual conversion. Keep the same profile for write preview. Recheck previously converted tracks in the output directory.

For `boombox-orphans --trash --batch` the two snapshots bracket the moves. Never edit or register tracks during the batch. A reference added in between may be found after the referenced file has already moved. Use strict mode when in doubt and consult the private journal before attempting recovery.
