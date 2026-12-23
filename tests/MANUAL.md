[English](MANUAL.md) / [日本語](MANUAL.ja.md)

# Acceptance tests for 1.3.0

Use approved dedicated data. Actual Music writes, recording and device erasure require permission covering that test. Use the exact final bottle for any hardware claims about library, convert and write-sd. Never substitute simulations or older releases. For explicitly authorized [acceptance by review](../distribution/README.md#acceptance) leave manual unverified.

## Integration tests

Use the [operation matrix](../EVENTS.md), schemas, exact expanded package and a fresh evidence directory.

```bash
export BOOMBOX_TEST_PACKAGE="$(cd build/dev-current && pwd -P)"
export BOOMBOX_EVIDENCE="$(mktemp -d "$PWD/build/review.XXXXXXXX")"
bash tests/check-cli.sh
bash tests/test_native_apps.sh
bash tests/test_events.sh
bash tests/test_event_review.sh
bash tests/test_event_media.sh
```

- In events/ compare JSONL, stderr and process status. Test 201 occurrences, isolated settings, IDs, range selection, pending and matched sessions, mixed copy and conversion, quoted and newline paths, missing tools, warnings, termination and restoration failure. Never advance recorded seconds for silence.
- In review/ synchronize SIGINT and SIGTERM to child SKIP/START and item 1000 of 5001. Verify one final state per track, remaining counts, settings, reasons and uninterrupted controls. Check silence, shifted ranges, profile resolution per target, names, permission failures, BOM, embedded U+FEFF, progress and read-only directories as a nonprivileged user.
- Run `osascript -l JavaScript tests/event_client.js "$PWD" "$BOOMBOX_EVIDENCE/review" --review`. For mutations use events/ with `--mutations copy` or media/ with `--mutations card`. Also run `--handoff` with events/. Reject single and combined inconsistencies even when individual rows satisfy schema. Compare plan count, success reason, copy format, target, order and digest. Previews and samples do not advance the workflow.
- In media/ use only generated images. Check identical labels on different media, content mutations, mismatched profiles, plans and exclusions. Include 201 tracks. Inspect progress during blocked discovery and probing. Validate planned versus actual order and every copied byte. Interrupt cleanup and copy independently. Any uncertain outcome requires reinspection. Match all T01–T22 cases to raw evidence.

## Installation and first permissions

Record source, package and bottle hashes. Inspect signed apps and localized resources before and after isolated fresh installation, upgrade and reinstall. Test links, language help and version for all ten commands, settings persistence, brew test and uninstall. Separate anonymous public retrieval from local fixtures. Never substitute a private build for the public byte stream.

Use separate, previously ungranted test environments with macOS in Japanese and English. Never reset permissions. Set the opposite CLI language and use a synthetic library. Check tracks, export, orphans and record requester, timing and purpose against [environment](../ENVIRONMENT.md). Check Music library access, Automation, direct audio capture and BlackHole input separately. Record actual wording and buttons separately from the ten signed key pairs. If no dialog appears mark it unverified. For each language start without settings, configure a test profile, convert synthetic audio, preview a dedicated image, then cancel with empty and incorrect labels. Verify existing contents. Compare normal and narrow terminals and redirected output.

## Library, recording and export

1. Back up the test library, destination and sessions. Record OS, version, audio routes and Music settings. Choose local, cloud, trimmed, protected and inaccessible tracks. Test same names by ID, duplicate numbers, missing disc, all discs zero, mixed numbering, unavailable fields and reordered playlists. Compare identities before output. Reject stale membership and mismatched compilation, paths or timing. Omit only IDs proven absent. Check album selection separately.
2. Compare source rate, depth and integer/float representation with known 44.1/48/96 kHz, 16/24-bit, 32-bit integer and float fixtures. Compare Music information on the same edition. Record unknowns rather than inferring from a decoder or lossless label. Check table, TSV, JSON, totals, collection directories and flat output.
3. Verify untouched and trimmed audio with packet hashes and duration, picture recovery, unchanged JPEG, PNG/WebP conversion, missing cover warnings and staged-file replacement. Protected tracks must be skipped by export. Use a permitted short test before real capture. Check channel layout, actual input rate, clipping, common attenuation and complete ALAC samples. Stop with Ctrl+C and check settings restoration and session path. Resume with incomplete, pending and completed files. Compare start, stop and duration at Play. A mismatch must not play or finish. Leave prior files in place.
4. Check direct capture separately from virtual input and manual routing. Unavailable devices, permission denial, unexpected track changes and silence must not silently succeed. Inspect hidden samples, full-length tracks, order and per-run logs. Simulate restore failure and verify retained output and recovery instructions.

## Compilations and mobile playback

Run `BOOMBOX_TEST_PACKAGE="$PWD/build/dev-current" bash tests/test_playlist_output.sh --evidence /absolute/new/location` for two three-track sets. Run `tests/test_compilation.sh` via Bash for five alternating tracks. Compare both producer orders, repeats, changed settings, pending resume and failures. Validate track/total, disc, compilation flag, track artist, album artist, cover and audio after conversion. Preexisting M3U8 and original bytes must be unchanged.

On iPhone and iPad separately copy audio alone to a fresh foobar2000 mobile location and rescan. Open each album once in the album list without M3U8. Check display, artist and order 001–003. At low volume check 季節 (440, 550, 660 Hz) and 再登場 (440, 550, 440 Hz). Record device, OS, app version and access method separately. Do not substitute Mac inspection or single-file NAS playback for this test.

## Import and artwork

Test only authorized files, URLs and browser access. Compare thumbnail candidates before Music registration. Inspect effective square, border symmetry, nested or noisy strips, dark edges, text, subtitles and central controls. Compare both download modes and re-extract the embedded JPEG. Verify metadata and audio independently. Check network, authentication and missing-format failures. Never publish signed URLs, cookies or personal images.

Use known AAC, ALAC, FLAC, MP3, video, integer PCM, float and 5.1 examples. Verify original bytes, channel order, tagged copies, duration, local location, ordinary playlist, repeated imports and re-registration after an authorized removal in a disposable library. Distinguish local registration, playlist membership and observed cloud state. Test partial failure, replaced copies and unconfirmed references. Never remove an uncertain copy.

## Diagnosis and Trash

Run diagnosis only on a controlled tree. Compare counts, all candidates, contents, dependencies and private full logs. Include playlist-only, stale API, cloud, missing, external, shared-path, Unicode, hard-link and symlink cases. For automated moves use synthetic destinations. Retry invalid input, reselect, cancel with EOF before Return, test lock contention, signals, logging errors, replaced ancestors and changed contents. Inject reference changes before, during and after moves. Compare stable strict and batch order and outcomes. Test relative, broken, cyclic and chained links. Benchmark 3,500+ synthetic tracks and 1, 10, 18, 22, 50 and 100 moves. Count two snapshots and four playlist passes after approval in batch. Separate simulated costs from Music timing and UI waits.

## Conversion and media

- Use nested albums with repeated names and previous work and converted folders. Check both preview and execution without write access. Preserve originals and previous outputs. Check MP3 V0/CBR, AAC targets, ALAC/FLAC depth and rate, multichannel choices, unsupported conversions, rate limits, unchanged copies and picture preservation. Compare same-format copies byte for byte. Test peaks over 0 dBFS, silence, nonfinite values, truncation, one-frame errors and incomplete retries. Replace input mid-conversion including same-size replacements and parent changes. Fail without saving a different track. Restore only generated fixtures for repeat tests.
- Check the three-track mixed workflow from export and recording through converted/ on an image. Inspect actual COPY order and compare bytes. Check ascending, descending and global shuffle, duplicate basenames, preserved directories and numbered flat targets. Check capacity including cluster rounding, conflicting file and directory names, aliases, too-long names and replaceable old paths.
- For device profiles compare registered UUIDs with a swapped same-label image. Check explicit options and conflicting caps. Empty and entirely excluded inputs must skip erasure. Change a source during the final card scan. Check refusal, original contents, interruption boundaries and partial counts. A real card and player require their own authorized test. Record actual playback order separately.
