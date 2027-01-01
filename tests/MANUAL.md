[English](MANUAL.md) / [日本語](MANUAL.ja.md)

# Test procedures

## Test selection

Apply this procedure to ongoing 1.9.1-dev work, the next independent re-acceptance and subsequent versions. Follow the [development principles](../AGENTS.md#standing-development-principles) and [owner decision #123](https://github.com/vasco9244/boombox-tools/issues/123). Keep each issue's acceptance criteria. See the [internal evaluation guide](../evaluation/README.md) for commands. The public 1.4.0 procedure below applies only to that release line. Selective development tests and inherited passes cannot replace required release CI, distribution checks or pre-publication review.

### Three stages

1. **Change regression.** For each fix, Codex compares the original reproduction with the same input after the change. Trace direct and indirect callers. Cover normal behavior, failures, boundaries and data protection. When changing both layers, verify the standalone CLI and record results in the issue before editing the GUI.
2. **Full regression.** At version completion or for broad changes such as shared infrastructure, Codex checks major features, interaction between them, serious past defects, failure protection, relevant performance and delivery routes. Provide the fixed candidate's commit, checksums, reproduction steps and outstanding items.
3. **Independent acceptance.** Work verifies candidate identity and independently checks user operations, fixes, development results, material risks and outstanding conditions. For re-acceptance prioritize previous failures, unverified conditions, changes and affected paths. Work makes the final decision and marks only independently verified passing issues Completed.

CLI tests cover business decisions, boundaries and real files. GUI tests cover operations, instructions, answers and how displays match CLI responses. Integration tests exercise representative user flows. Avoid repeating the CLI matrix in the GUI. Combine checks guaranteeing the same result through the same path. Preserve checks for different harms or stages. Test count in either direction is not a goal.

### Examples

Combine the required coverage for overlapping changes. Omit a check only if unaffected and not required by an individual acceptance criterion.

| Change | Required checks | What may be omitted and why |
|---|---|---|
| GUI wording only | Actual screens in affected languages, long text, actions and answers, no rerun on language change | Skip 203 tracks and Cask reinstall when processing and packaging are unchanged |
| CLI capacity calculation | Allocation units, added bytes, complete reuse, total before erase and measured free after erase, each below, equal, above and unknown, write protection and representative GUI display | Import and icon checks do not contribute to capacity |
| Shared destination validation | Full regression including add, empty, cancel, replacement or disconnect after approval, aliases, links, sibling and scope protection and GUI integration | Avoid repeating every format for each route when encoding paths are unchanged |
| Recording cache management | Valid reuse, missing or corrupt data versus temporary read failures, selective consent, cancel, restart, SQLite and files, temporary file recreation and deletion authority | Skip display order permutations that call identical storage logic |
| Packaging, signing or dependencies | Identity, signatures, inventory, fresh install, upgrade, reinstall, Finder and Dock, links, conflicting or missing dependencies and actual tool calls. Check launcher startup separately | Skip the full recording matrix if processing and runtime dependencies are unaffected |

### Evidence

For each condition record version, commit, artifact, environment, input, expectation, observation, evidence and remaining work. Distinguish **independent execution now**, **independent review of saved evidence**, **inherited pass**, **simulation** and **not run or environment blocked**. For inheritance identify the baseline, differences, dependency and environment impact and why the condition is unaffected. Retest when support is insufficient. If blocked, report the stage, reason and unverified scope. Never count an unverified check as passing.

Keep acceptance criteria within the specification. Separate hypotheses from confirmed defects. State reproduction conditions or concrete evidence and the user impact. Check for duplicates and file each new defect as a separate `bug` issue with reciprocal links to the feature issue. Keep personal information and private logs out of public issues.

---

# Acceptance tests for 1.4.0

Use approved dedicated data. Actual Music writes, recording and device erasure require permission covering that test. Use the exact final bottle for any hardware claims about library, convert and write-sd. Never substitute simulations or older releases. For explicitly authorized [acceptance by review](../distribution/README.md#acceptance) leave manual unverified.

## Regression results

Use a new absolute output directory for each run. No Music library or physical device is needed. From the checkout run

```bash
mkdir -p build
out="$PWD/build/check-$(uuidgen)"
bash tests/regression.sh preflight "$out"
jq '.checks, .results' "$out/summary.json"
bash tests/test_preflight.sh
```

Check the following independently in the logs.

- `aac44100` and `aac48000` each use a synthetic stereo WAV and afconvert. Confirm the encoded format and rate. If either is unavailable, run the remaining cases of `test_aac`. The missing Core Audio padding, PCM and exact copy checks remain outstanding for that rate.
- `adts` uses fixed synthetic silence with a checked digest. Confirm AudioToolbox open, decoder query and decoded frames independently of both encoders. If unavailable, run the other `test_orphan_tree` checks. The product must still recognize ADTS after recovery.
- `exfat` creates a new temporary image. Match backing path, device, disk image protocol, mount, format and label. Check detach and cleanup, including partial attachment and interruption. Inspect retained scratch space if cleanup fails. Never detach by volume name. Run `test_event_media` only with a working image environment.

For the full run, inspect `evidence/regression/summary.json` and each named log. Exit 0 requires PASS. Exit 2 means BLOCKED by an independent prerequisite. Exit 1 means FAIL, including an abnormal test, inconsistent evidence or cleanup failure. FAIL takes precedence. Interrupts retain signal status. Partial suites use internal exit 77 and cannot pass. An unexpected 77 is a failure. Check the target, stage, reason, untested scope and retry instructions. The offline test exercises individual and combined failures, product mismatch, interruption, missing results and recovery. Restore the prerequisite and rerun the full [build](../BUILD-SPEC.md#development) without exclusions. Compare actual suite results independently of diagnostic wording.

## Integration tests

Run `bash tests/test_compilation.sh` with the expanded package specified below. Check native ID3 frames and AVFoundation on a mixed playlist and on MP3 re-encoding at 32 kHz. Require a single `TCMP=1`, no equivalent TXXX, intact artwork and custom tags, and byte-identical passthrough. Ordinary albums must not gain an active flag. Run `bash distribution/tests/release.sh` offline to check same-tree tag substitution, missing decisions and a UTC date change between uploads. Resume with renewed fictional records and verify that each file was sent once.

Test full and trimmed AAC/ALAC and full FLAC with mixed-case, space-padded aliases. Check the standard flag, original album artist selection and unrelated items. With a conflicting saved file and matching receipt hashes, both producers must refuse preview and execution without making changes. Check both orders of competing ID3v2.3/v2.4 flags, single flags and absence. Inspect the output frames directly and compare passthrough files byte for byte.

Run `bash tests/mp3_unsync.sh` on the same package. Compare 15 ID3v2.3 arrangements of picture, title, artist and compilation flags with and without unsynchronisation. Include 12 cases with Japanese UTF-16 text, extended headers and padding. For 32 kHz re-encoding, compare complete JPEGs and text using direct frame inspection and AVFoundation. Compare entire passthrough files. Force the encoder to drop artwork or text and verify that the converter neither saves nor reports a verified artifact.

Use two distinct JPEGs. Test Other and Front in both orders, Back and Front in both orders, Front alone and Other alone, with and without unsynchronisation. Also check Other and Back in both orders, a GIF alone and a GIF preceding Front. In all 20 cases check the picture bytes or expected absence of a picture, title and artist. In both unsynchronisation modes force substitution of the wrong image at encode time. Require exit 1, one failure, zero saves, no artifact events and an unchanged input.

Add 13 cases with no eligible picture. Nine cover text only, PRIV, back cover only, title only, artist only and neither field. For the other four, use an ID3v2.3 body of zero bytes or 16 bytes of padding, each with the unsynchronisation flag on and off. Verify that these four files encode at 32 kHz without a title, artist or image. Check successful re-encoding, unchanged inputs and byte-identical passthrough copies for all 75 inputs.

In fresh directories inject a front cover into the 13 cases. For the four empty or padding-only tags also inject a title and an artist in separate runs. For inputs with a cover, drop title only, artist only and both in each unsynchronisation mode. Modify only the encoder invocation. Check these 27 temporary files by direct parsing and AVFoundation. Confirm the intended fault, exit 1, one failure, zero saves, no artifact event or final file, and unchanged input in every case.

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
- In review/ synchronize SIGINT and SIGTERM to child EXCLUDED/START and item 1000 of 5001. Verify one final state per track, remaining counts, settings, reasons and uninterrupted controls. Check silence, shifted ranges, profile resolution per target, names, permission failures, BOM, embedded U+FEFF, progress and read-only directories as a nonprivileged user.
- Run `osascript -l JavaScript tests/event_client.js "$PWD" "$BOOMBOX_EVIDENCE/review" --review`. For mutations use events/ with `--mutations copy` or media/ with `--mutations card`. Also run `--handoff` with events/. Reject single and combined inconsistencies even when individual rows satisfy schema. Compare plan count, success reason, copy format, target, order and digest. Previews and samples do not advance the workflow.
- In media/ use only generated images. Check identical labels on different media, content mutations, mismatched profiles, plans and exclusions. Include 201 tracks. Inspect progress during blocked discovery and probing. Validate planned versus actual order and every copied byte. Interrupt cleanup and copy independently. Any uncertain outcome requires reinspection. Match all T01–T22 cases to raw evidence.

## Installation and first permissions

Record source, package and bottle hashes. Inspect signed apps and localized resources before and after isolated fresh installation, upgrade and reinstall. Test links, English help and version for all ten commands, settings persistence, brew test and uninstall. Separate anonymous public retrieval from local fixtures. Never substitute a private build for the public byte stream.

For each OS language start without settings, configure a test profile, convert synthetic audio, preview a dedicated image, then cancel with empty and incorrect labels. Verify existing contents. Compare normal and narrow terminals and redirected output.

### First permission prompts (#9)

Run **5 operations per OS language, 10 in total**. Start each cell from a fresh copy of a test environment with no prior grants and a synthetic Music library. Never reset permissions. In Terminal, prefix each command with `boombox-` and use the English CLI in both environments. Record the **observed dialog count** in each cell, including zero. A dash means untested.

| Operation | What to check | Japanese OS, English CLI | English OS, English CLI |
| --- | --- | --- | --- |
| `tracks` | List the test album in order | — | — |
| `export --dry-run` | Preview the album without writing audio | — | — |
| `orphans` | Diagnose references in the test media folder without `--trash` | — | — |
| `record --dry-run` | Preview the recording plan without playback or capture | — | — |
| `record --test` | Check selection, then capture a short authorized test tone from Music | — | — |

For the last row, count dialogs during selection and capture together, noting the stage of each. Keep the recording result (#27) separate. For each dialog record the actual requester, timing, permission, language, text and buttons. Compare with [environment](../ENVIRONMENT.md) and the OS language. Mark any app-specific text that macOS did not show as **unverified**, even if the signed resource matches.

Check the signed usage descriptions separately for each language (**8 + 1 = 9**). Each of the four helpers has library access (`NSAppleMusicUsageDescription`) and Music control (`NSAppleEventsUsageDescription`). Only record adds direct capture (`NSAudioCaptureUsageDescription`) to this set.

Check that `NSMicrophoneUsageDescription` is absent and no microphone prompt appears. On a test Mac without virtual inputs, compare default input, output and alerts before and after test, full recording and resume. A simultaneous test tone from another app must stay out of the recording.

## Library, recording and export

- Run `BOOMBOX_TEST_PACKAGE="$PWD/build/dev-current" bash tests/record_failure.sh` for each extracted package. An optional new absolute directory retains synthetic evidence. Check the second take failing in a two- and three-track album, preview, retry, saved file identity, samples and events using structured evidence. The native self-test sends variable-sized buffers through the direct writer, including missing timestamps and forward and backward jumps.
- In a disposable test Mac only, compare a first authorized run and an already authorized run with the same synthetic tone, OS and English CLI. Keep the guest's stderr, exit code, TSV and details before discarding it. Match the track number, input format, DIRECT stage (setup, warmup, start, playback or drain), frame counts, untimed frames, expected/actual position on a gap and any subsequent verification error. Require exit 0 and a nonempty playable sample. Check that a failed take is never published. Never reset permissions. A synthetic callback test cannot establish the cause of a VM failure.

1. Back up the test library, destination and sessions. Record OS, version, audio routes and Music settings. Choose local, cloud, trimmed, protected and inaccessible tracks. Test same names by ID, duplicate numbers, missing disc, all discs zero, mixed numbering, unavailable fields and reordered playlists. Compare identities before output. Reject stale membership and mismatched compilation, paths or timing. Omit only IDs proven absent. Check album selection separately.
2. Compare source rate, depth and integer/float representation with known 44.1/48/96 kHz, 16/24-bit, 32-bit integer and float fixtures. Compare Music information on the same edition. Record unknowns rather than inferring from a decoder or lossless label. Check table, TSV, JSON, totals, collection directories and flat output.
3. Verify untouched and trimmed audio with packet hashes and duration, picture recovery, unchanged JPEG, PNG/WebP conversion, missing cover warnings and staged-file replacement. Protected tracks must be skipped by export. Use a permitted short test before real capture. Check channel layout, actual input rate, clipping, common attenuation and complete ALAC samples. Stop with Ctrl+C and check settings restoration and session path. Resume with incomplete, pending and completed files. Compare start, stop and duration at Play. A mismatch must not play or finish. Leave prior files in place.
4. Check direct capture. Unavailable devices, permission denial, unexpected track changes and silence must not silently succeed. Inspect hidden samples, full-length tracks, order and per-run logs. Simulate restore failure and verify retained output and recovery instructions.

## Compilations and mobile playback

Run `BOOMBOX_TEST_PACKAGE="$PWD/build/dev-current" bash tests/test_playlist_output.sh --evidence /absolute/new/location` for two three-track sets. Run `tests/test_compilation.sh` via Bash for five alternating tracks. Compare both producer orders, repeats, changed settings, pending resume and failures. Validate track/total, disc, compilation flag, track artist, album artist, cover and audio after conversion. Preexisting M3U8 and original bytes must be unchanged.

Run the example from an English or Japanese shell with a new directory each time. Verify both sets of three files with ffprobe, including each title and artist. The CLI always uses English.

Check standard and mdta M4A with and without previous album tags. Use ffprobe to verify the standard outputs. For mdta, check that the error names the layout, no file or completion is published for that position, and previous completions are unchanged.

Compare two free-form tags in a three-second ALAC original, full export and 0.5–2.5 second excerpt. Check bytes and decoded values. Test missing and stale shared records, including recording first. For session-only completions and pending saves on either side of publication, use matching hashes with wrong tags or `mdta`. Preview and execution must stop before playback and leave the destination unchanged. Restore matching files and verify recovery.

Run `test_playlist_recovery.sh` with mismatched album, compiler and count in pending copies. Check refusal before playback, unchanged files and successful recovery with the original settings after preferences change. Remove only the shared state and change a title in both production orders. Include older order sheets, sample-only output and unrelated files. In `test_compilation.sh`, replace or edit a synthetic source at FFmpeg startup. Check for failure with no artifact and zero completions. Restore an older empty checkpoint beside a numbered export and confirm that even a later track is blocked. Restore the correct record and retry.

With the correct record restored, expect success, 001 unchanged and only 003 saved with the original album artist. First-run unrelated conflicts and repeated exports with no new copies must still report collisions without overwriting. Limit file size only in the child process to simulate a failed snapshot write. Expect no leftover snapshot or completed entry. Reject changed bytes even with size and mtime restored.

Change only the source attributes, then test a temporary overwrite restored before verification. For both, compare the output byte for byte with the stable control. Run the MP3 cases included in `test_compilation.sh` for ID3v2.3 and ID3v2.4 with compilation off, on and missing. Inspect whole tracks and excerpts for one compilation flag, preserved custom text, packet identity, unchanged passthrough copies, and refusal of conflicting old pending and completed files.

Run `test_native_apps.sh` in both locales. Check the three Music error codes and Music settings restoration messages in English. Use the synthetic playlist recovery test to change or remove the first export or a take from another range before resuming. Check that both preview and execution stop before Play and leave all files intact. Compare a test take alone with one beside a prior export after loss of the shared state. For trimmed mdta, verify the original custom tag and the absence of a trim log or new completion.

On iPhone and iPad separately copy audio alone to a fresh foobar2000 mobile location and rescan. Open each album once in the album list without M3U8. Verify album artist `Various Artists` and check each title, track artist and tone at low volume. In 再登場 the first song must appear again at 003 with track number 3/3. Record device, OS, app version and access method separately. Do not substitute Mac inspection or single-file NAS playback for this test.

| Position | 季節 | 再登場 |
| --- | --- | --- |
| 001 | 春 #1 & 100% + / Artist A / 440 Hz | 春 #1 & 100% + / Artist A / 440 Hz |
| 002 | 夏 の 音 / Artist B / 550 Hz | 夏 の 音 / Artist B / 550 Hz |
| 003 | 秋 (夜) / Artist C / 660 Hz | 春 #1 & 100% + / Artist A / 440 Hz |

## Import and artwork

Test only authorized files, URLs and browser access. Compare thumbnail candidates before Music registration. Inspect effective square, border symmetry, nested or noisy strips, dark edges, text, subtitles and central controls. Compare both download modes and re-extract the embedded JPEG. Verify metadata and audio independently. Check network, authentication and missing-format failures. Never publish signed URLs, cookies or personal images.

Use known AAC, ALAC, FLAC, MP3, video, integer PCM, float and 5.1 examples. Verify original bytes, channel order, tagged copies, duration, local location, ordinary playlist, repeated imports and re-registration after an authorized removal in a disposable library. Distinguish local registration, playlist membership and observed cloud state. Test partial failure, replaced copies and unconfirmed references. Never remove an uncertain copy.

## Diagnosis and Trash

Run diagnosis only on a controlled tree. Compare counts, all candidates, contents, dependencies and private full logs. Include playlist-only, stale API, cloud, missing, external, shared-path, Unicode, hard-link and symlink cases. For automated moves use synthetic destinations. Retry invalid input, reselect, cancel with EOF before Return, test lock contention, signals, logging errors, replaced ancestors and changed contents. Inject reference changes before, during and after moves. Compare stable strict and batch order and outcomes. Test relative, broken, cyclic and chained links. Benchmark 3,500+ synthetic tracks and 1, 10, 18, 22, 50 and 100 moves. Count two snapshots and four playlist passes after approval in batch. Separate simulated costs from Music timing and UI waits.

## Conversion and media

- Use nested albums with repeated names and previous work and converted folders. Check both preview and execution without write access. Preserve originals and previous outputs. Check MP3 V0/CBR, AAC targets, ALAC/FLAC depth and rate, multichannel choices, unsupported conversions, rate limits, unchanged copies and picture preservation. Compare same-format copies byte for byte. Test peaks over 0 dBFS, silence, nonfinite values, truncation, one-frame errors and incomplete retries. Replace input mid-conversion including same-size replacements and parent changes. Fail without saving a different track. Restore only generated fixtures for repeat tests.
- Check the three-track mixed workflow from export and recording through converted/ on an image. Inspect actual COPY order and compare bytes. Check ascending, descending and global shuffle, duplicate basenames, preserved directories and numbered flat targets. Check capacity including cluster rounding, conflicting file and directory names, aliases, too-long names and replaceable old paths.
- For device profiles compare registered UUIDs with a swapped same-label image. Check explicit options and conflicting caps. Empty and entirely excluded inputs must skip erasure. Change a source during the final card scan. Check refusal, original contents, interruption boundaries and partial counts. A real card and player require their own authorized test. Record actual playback order separately.

## Reproducing individual checks

Run from the repository root with BOOMBOX_TEST_PACKAGE set to the expanded build as above. Use the same verified build throughout. Give each evidence export a new absolute path. Run `bash tests/test_language.sh` to compare locales. Do not rerun a test against a directory you want to preserve.

### Identities, selection and quality

1. Keep separate records for CI, a locally installed bottle, an anonymous install and the actual device. Resolve the installed keg with `brew --prefix vasco9244/boombox-tools/boombox-tools`. Check the real executable, `--version` and `--help` of all ten entries. Verify the installed receipt and the SHA-256 of the bottle and its payload against the accepted build. No permissions are needed to print help. Compare the signed usage strings independently of what macOS actually displayed.
2. Run `bash tests/test_collection_workflow.sh --evidence "$PWD/build/collections-check"`. Check the eight cases, duplicate album titles, mixed protected and local items, excluded rows and uncertain protection. Compare durations with ffprobe. For manual read-only tests choose a known ID from `boombox-tracks --list`, check `boombox-tracks --album-id "$album_id"` and compare with the same selection in Music. Run `boombox-export --dry-run --album-id "$album_id"` and `boombox-record --dry-run --album-id "$album_id"` from an empty destination. Compare every row and the original order. Neither preview creates a recording session or writes songs.
3. Use `bash tests/test_source_format.sh` to check known source properties. For an authorized manual selection, compare `boombox-tracks --playlist "Mix"` with `boombox-tracks --format tsv --playlist "Mix"` and JSON. Match by version and track identity, including repeated items. Distinguish downloaded audio from streaming-only tracks. Record whether the reference is Music track information or playback quality. Do not start playback for a metadata query. A sample rate alone is a valid partial answer.
4. Run `bash tests/test_record_audio.sh` for synthetic CAF and injected responses. Inspect the decoded peak before and after encoding, sample count, gain and channels. Never attenuate an in-range control just because a different sample needed attenuation. Compare the selected Music route, engine device, output level and previous settings after failure. For an authorized playback test check for missing starts, an audible tail from the previous track and silent capture. Record listening results separately. A successful `--test` cannot count as a completed full recording.
5. Repeat subset previews with `--from 3 --limit 2`, checking the original track positions and number of eligible items. Interrupt a controlled run and preserve all files. Set `session` to the JSON path shown after `INFO Path for --resume` and try `boombox-record --dry-run --resume "$session"` before resuming. Check each of a missing output, an altered completion, a pending save and an unchanged completed entry. Frozen album fields must survive a change of default artist. Never overwrite an existing output to get a passing count.

### Artwork and registration

Run `bash tests/test_video_download.sh` and `bash tests/test_video_swift.sh`. With permission to test a real site, request thumbnails only with yt-dlp `--skip-download --write-all-thumbnails` in a separate directory. Keep the candidate ID, type, sizes, effective region, chosen coordinates and rationale. Compare against an unmodified preview. Include a case with no plain candidate and verify the warning. Extract the result with `ffmpeg -v error -i ready.m4a -map 0:v:0 -c:v copy -frames:v 1 -f image2pipe -` and compare the bytes. Check both regular mode and `--best`. An image being square is insufficient evidence.

For authorized video tests compare `boombox-import-ytdlp --dry-run "URL"` with the chosen audio stream, uploader, Japan time and registration target. Verify AAC packet preservation or lossless storage of decoded audio, peak handling and the stored cover. Use a test playlist and repeat the same URL. Inspect track and playlist counts separately. For `boombox-import-file --dry-run` use only disposable copies. Verify the codec, channel layout, marker and final file reference before interpreting a repeated import. Model a permission denial and a partial playlist operation. A cloud state that cannot be observed stays unknown.

### Reconciliation and interruptions

- Run `bash tests/test_orphan_tree.sh`. Distinguish ADTS from AAC in M4A. On system-dependent results keep the fixture digest, file-open status, decoder list and byte counts. In a controlled tree change the target after approval, exchange the parent directory, add a child and change an intermediate relative link. Check both broken→broken and working→working path changes. An unsafe resolution must stop the operation. Verify that recovery information includes both actual paths.
- `bash tests/test_orphans.sh` uses simulated destinations. Its separate `--real-trash` check requires explicit owner permission. Do not empty Trash. On a signal compare moved, kept, failed and untouched counts. Confirm a failed file prevents moving its parent. A partial EOF after y must leave a diagnosis but no move journal.
- Run `bash tests/benchmark_orphans.sh --check-batch` on generated data. For stable input expect 34,040 membership rows, 7,028 reference checks and two full indexes at every size. Measure mounted volume checks separately. Use `--compare-links` for one-, two- and three-link paths. Use `--baseline "$repo" "$sha"` only with reviewed code. Separate elapsed time from the number of scans. The optional `bash tests/compare_orphan_music.sh --read-only` accesses an actual library and needs separate permission.

### Portable media checks

1. Use `bash tests/test_scrb2_image.sh --collisions "$keg/bin/boombox-writesd" "$new_evidence"` with the exact keg, a new absolute directory and no physical destination. Confirm the regular-file image and mounted device before any test writes. Preserve the sentinel and system directories on cancel, wrong name, source changes and collisions. Compare the actual COPY sequence and file bytes. A sorted directory listing alone cannot prove order.
2. For `--shuffle` inspect numbering across all folders. Check duplicate original basenames and the maximum encoded filename before approving erasure. For a mixed playlist compare actual writes 001, 002 and 003 from converted/ with the assigned export and recording numbers. Verify a profile that has been transferred must be registered again. A swap to another volume with the same label must fail.
3. For AAC-only and ALAC-only inputs under an MP3 write profile, check zero eligible results in preview and normal execution. Compare empty input to 77 AAC plus 124 ALAC files. Require exit 1 without an erase prompt. Include an eligible song to verify that destination inspection starts. Separate the actual erase count from verified copies when interrupting an operation.
4. Use `bash tests/test_mp3_input.sh` for source swaps and the 96 MiB memory case. Compare source and output digests and check the helper's peak resident memory below 64 MiB. Exercise `--format aac` and same-format copies, rate caps, multichannel exclusions and nested paths. Repeat `bash tests/test_save.sh` with BOOMBOX_TEST_SAVE_VOLUME pointing only at an independently verified temporary test image if checking filesystem-specific exclusive save behavior. For the installed workflow see [receiver tests](../distribution/README.md) and `--installed`.

## 1.4.0 checks

- Use the #26 recording failure test above for structured events, saved output and recovery. Run `bash tests/test_presentation.sh` separately. Without recording or converting, replay two- and three-track failures, uncertain saves, interruption, samples, retry instructions and 199 saves plus one existing file across all three detail modes.
- Use `bash tests/test_language.sh` to verify English, exit 2 and failure events for removed options. Check profile creation, editing, switching, cancellation and all four copy formats in `test_profiles.sh`. Verify case variants of work/ and output protection in `test_recursive_conversion.sh`.
- Check incomplete records, equal and conflicting aliases, preserved files and successful verified recovery in `test_playlist_recovery.sh`, `test_compilation.sh` and `test_playlist_output.sh`.
