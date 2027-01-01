[English](README.md) / [日本語](README.ja.md)

# Boombox Tools

Use the music you manage in Music on your Mac to make an SD card or USB drive for a boombox, car stereo or portable player. Choose a playlist or album of purchased music or imported CDs. Keep its order or shuffle across folders. Use Music for CD imports, tags and playlist editing. Only import, record or copy audio you are entitled to use.

## Install and check

This guide covers **1.4.0** for Apple Silicon and macOS 27 or later. For library commands sign into Music as needed, select the intended library and make files available locally. See [permissions and storage](ENVIRONMENT.md). Standalone conversion and card preparation do not require Music. The package includes prebuilt tools and signed helpers. Homebrew manages FFmpeg (including ffprobe) and yt-dlp.

Install [Homebrew](https://brew.sh/), complete the shell setup it prints, and check `brew --version`. Inspect the custom tap and trust only the formula you intend to install.

```bash
brew tap vasco9244/boombox-tools https://github.com/vasco9244/boombox-tools.git
brew trust --formula vasco9244/boombox-tools/boombox-tools
brew install vasco9244/boombox-tools/boombox-tools
brew test vasco9244/boombox-tools/boombox-tools
boombox-config --version
boombox-tracks --help
```

No removable media or recording is needed for installation checks. Homebrew trust is separate from macOS permissions. If blocked, inspect the source, signature and permissions. Leave system security enabled. See [building from source](BUILD-SPEC.md) for local development.

Finish all running jobs before changing the installation. Upgrade an existing installation with

```bash
brew update
brew upgrade vasco9244/boombox-tools/boombox-tools
brew test vasco9244/boombox-tools/boombox-tools
```

To remove, use `brew uninstall vasco9244/boombox-tools/boombox-tools` and optionally `brew untap vasco9244/boombox-tools`. Settings and working files remain. Check `type -a boombox-tracks` for stale paths. Never force a link over an unrelated tool.

## Display and personal settings

```bash
boombox-config --preferences
boombox-config --playlist-album-artist "DJ Mix"
boombox-tracks --playlist "Mix"
boombox-config --clear-playlist-album-artist
```

The CLI uses English in every locale. Keep track titles, profile names and paths in their original language. macOS chooses the permission dialog language. Put `--quiet` or `--verbose` before the operation. Both retain warnings, failures and confirmations. `--preferences` reports `playlist_album_artist` and `artist_configured`. A saved `language` key has no effect. Reading preserves the file and the next settings save omits that key.

Run `boombox-config` and choose artist to set `playlist_album_artist` interactively. The initial suggestion is your Mac full name. Type your choice, including a nickname, then confirm with y. Remember that anyone with the file can read its tags. You can leave it unset for `Various Artists`. Give one settings operation per invocation.

## Make a card

Start with a new empty working directory for every plan. A card preview requires the intended medium. First inspect the decisions and duration.

```bash
boombox-tracks --playlist "Mix"
boombox-export --dry-run --playlist "Mix"
boombox-record --dry-run --playlist "Mix"
```

### Take a playlist with you as one album

In a fresh directory, run either producer first.

```bash
boombox-config --playlist-album-artist "DJ Mix"
boombox-export --playlist "Mix"
boombox-record --playlist "Mix"
```

The playlist title becomes the album. The chosen compiler (default `Various Artists`) becomes album artist. Each file is marked as a compilation, disc 1 of 1 and its position out of the original count. Track artists, titles and artwork stay with each track. Original files stay untouched. Tagging does not re-encode audio. Keep the same directory and hidden state for the second step. Names stay fixed for this job. Use a fresh destination for changed order or playback bounds. No M3U8 is generated or updated. Existing lists are left alone.

M4A with `mdta` tags cannot be exported to a compilation, even with a playback range. Original files and completed tracks remain intact. To resume, keep every completed track, including exports, with the original `.playlist-<ID>.json`. If the record is missing, restore the matching backup or start again in another empty folder.

Skip recording if unnecessary. Otherwise [check Music capture permissions](LIBRARY.md#record-playback), try `boombox-record --test --playlist "Mix"` and review the result before recording. Keep completed songs, session JSON, logs, hidden working files and completion records together. After interruption check `boombox-record --dry-run --resume "$session"` before `boombox-record --resume "$session"`, using the exact session path printed. Do not empty this directory between tasks. Only tracks exceeding the 24-bit range receive common attenuation. This cannot repair existing distortion.

Export and recording try the same track for missing cover art. JPEG stays intact. PNG/WebP are converted to JPEG on white. Artwork failure alone warns and keeps audio. A changed staged file stops saving that track. Unchanged copies never repair missing pictures. Check access and repeat the producers in a fresh directory if necessary.

### Choose a device and convert

Built-in settings use MP3 VBR V0, volume `SCR-B2` and ascending folders. Read the device manual for capacity, filesystem, folder depth, track limits, channel count, rates and formats. For a hypothetical MP3 player with a hard 192 kbps limit, use `boombox-config --new Car`, choose `n` at the copy-only prompt, then `mp3`, `-` for extra passthrough, 192 for both target and maximum, 48000 Hz as the limit, no depth limit, `stereo`, the volume name (for example `CAR`) and `ascending`. A target alone leaves existing 320 kbps MP3 untouched.

```bash
boombox-config --show Car
boombox-convert --profile Car --dry-run
boombox-convert --profile Car
(cd ./converted && boombox-writesd --profile Car --ascending --dry-run)
```

For a 24-bit/96 kHz player, create `boombox-config --new HiRes` with `n` for copy-only, FLAC, passthrough `aac,mp3`, limits of 96000 Hz and 24 bits and the actual volume name (for example `MUSIC`). For an AAC player, create `boombox-config --new Stereo` with `n` for copy-only, AAC, no extra passthrough, no bitrate cap and its own volume (for example `STEREO`). Choose ascending order and allow conversion. Use a separate working folder for each device. A different folder alone still inherits the default profile, including any 192 kbps cap.

Preview with `boombox-convert --profile HiRes --dry-run` or `boombox-convert --profile Stereo --dry-run`. Use `boombox-convert --profile HiRes` or `boombox-convert --profile Stereo` for the corresponding device. New AAC targets 256 kbps. Existing eligible AAC or MP3 of the requested kind is copied byte for byte. If an MP3 exceeds device limits such as the sample rate, the converter re-encodes it when the profile allows. No MP3 to AAC or lossy to lossless conversion. New lossy encodes are decoded in full. Overshoots trigger retries from the original. Unchanged copies warn without attenuation.

Conversion scans M4A, MP3 and FLAC recursively and preserves relative paths under `converted/`. Existing outputs are skipped. Exclusion means a known incompatibility. Damaged input or a resulting file outside the limits is a failure. Inspect saved results and errors before writing. Conversion skips top-level `converted/`. Check the preview for previous output in `work/`, now an ordinary input folder. Writing scans both if called from the parent.

`boombox-config --path` shows the settings location, normally `~/.config/boombox-tools/config.json` or under absolute `XDG_CONFIG_HOME`. Settings are created on first save. `--reset` requires confirmation. [Transfer profiles](CLI-SPEC.md#personal-settings) and register media again when moving.

### Before a real write

Use a dedicated, backed-up volume. Check the source, destination, order, count, capacity and erase scope. For mixed user data, bind the device by UUID using `boombox-config --register Car` first. Registration does not erase data. For other devices, substitute the matching profile when registering. **Typing the exact displayed volume name on each run authorizes erasure of all user data including hidden items**, except preserved top-level macOS directories. Press Return without typing to cancel. Never change inputs or swap media during a job. After a partial failure inspect the medium and backup. Automatic rollback is unavailable. See [card checks](SD-CARD.md).

## Commands

| Command | Purpose |
| --- | --- |
| `boombox-tracks` | Review order, original format, duration and plan |
| `boombox-export` | Copy eligible local tracks |
| `boombox-record` | Record Music playback |
| `boombox-import-file` | Register local audio and video soundtracks |
| `boombox-import-ytdlp` | Import audio from a supported video |
| `boombox-info` | Inspect one selected Music track |
| `boombox-orphans` | Diagnose references and optionally move selected items to Trash |
| `boombox-config` | Manage profiles and preferences |
| `boombox-convert` | Prepare compatible audio |
| `boombox-writesd` | Preview or write removable media |

Run each with `--help`. For automation, check `--capabilities` and [events](EVENTS.md) first. `--events` streams supported operations, including write previews only. Also see [compilations](PLAYLIST-SPEC.md), [orphan safeguards](ORPHANS-SPEC.md), [testing](tests/MANUAL.md) and [distribution](distribution/README.md).

## What has been checked

During 1.0.0 development, 200 MP3s were read back and playback was checked on an SCR-B2. Virtual exFAT tests in 1.1.1 and synthetic workflow tests in 1.2.0 are historical evidence. Examples here are possible settings. Check your particular device, current permissions and playback separately.

Report successes and problems in [GitHub Issues](https://github.com/vasco9244/boombox-tools/issues). Follow up on the same issue. Include the model, versions, medium, audio settings and expected and actual results. Omit personal details, original audio and raw logs.

[GPL-3.0-or-later](LICENSE) · [Acknowledgements](THIRD_PARTY_NOTICES.md)

### Preview and write from `converted/`

Choose **one row** for your device. Run the preview first. Check the displayed volume and order, then run the command in the last column only if you intend to erase and replace the contents. Keep the same options and remove only `--dry-run`. Ascending and descending keep folders. Shuffle numbers all tracks in the root and can produce a different sequence on each run.

| Device and format | Preview | Write after confirmation |
| --- | --- | --- |
| Car · MP3 | `boombox-writesd --profile Car --ascending --dry-run` | `boombox-writesd --profile Car --ascending` |
| Car · MP3 | `boombox-writesd --profile Car --descending --dry-run` | `boombox-writesd --profile Car --descending` |
| Car · MP3 | `boombox-writesd --profile Car --shuffle --dry-run` | `boombox-writesd --profile Car --shuffle` |
| HiRes · FLAC + AAC/MP3 | `boombox-writesd --profile HiRes --ascending --dry-run` | `boombox-writesd --profile HiRes --ascending` |
| Stereo · AAC | `boombox-writesd --profile Stereo --ascending --dry-run` | `boombox-writesd --profile Stereo --ascending` |

## Upgrading to 1.4.0

- The CLI now uses English. Remove --language, --set-language and --clear-language. Use boombox-config --preferences for artist settings only. Keep a backup of invalid profiles and correct their names.
- Use boombox-record --test --playlist "Mix" for Music-only capture. Remove --direct, --blackhole, --soundsource, --device NAME and --devices. Virtual inputs are no longer supported.
- Use boombox-tracks --list for both producers and boombox-export --output ./out --playlist "Mix" instead of a trailing directory. Use --format mp3, --format aac, --format alac or --format flac instead of --mp3, --aac, --alac or --flac. Replace --reverse or -r with --descending and -s with --shuffle.
- Preview conversion first. Previous output under work/ is now eligible input. Resume only with identifiable playlist records, matching original settings and canonical compilation tags. Keep uncertain work intact and use an empty folder.

`SAVED` counts new saves, `VERIFIED` previously completed tracks confirmed from records, `EXISTING` unverified same-name outputs, `EXCLUDED` ineligible items, `FAILED` failed attempts and `PENDING` planned or untouched items. Check `SAMPLE`, `INTERRUPTED` and `UNCONFIRMED` separately. Each occurrence counts once. Automation uses structured codes, independent of these labels.

Choose copy-only first in `boombox-config --new Player` or `--edit Player`. With `y`, bitrate, rate, depth and channel limits apply to all four formats. Only preserve or exclude multichannel audio. `--format mp3 --copy-only` still accepts compatible MP3, AAC, ALAC and FLAC. With `n`, select format, additional passthrough formats and applicable encoder options. Review before saving. Invalid names such as `--Player` stop loading. Back up and repair the file, including the default name.
[Evaluation GUI translation guide](TRANSLATING.md)

For 1.9.1-dev internal tests see the [evaluation write workflow](evaluation/README.md).
