[English](CLI-SPEC.md) / [日本語](CLI-SPEC.ja.md)

# Command contract

Run any installed command with `--help`, `--version` or `--capabilities` alone. Use argument arrays. Resolve the actual commands and verify the version and build commit before combining jobs. Put options before names. See [events](EVENTS.md) and the shared [JSON](CLI-v1.schema.json) and [JSON Lines](CLI-v2.schema.json) contracts.

| Entry | Input, action and side effects |
| --- | --- |
| `boombox-tracks` | Select a named album or playlist, `--list` candidates, or request text, TSV or JSON. No playback. |
| `boombox-export` | Preview, copy or trim eligible files to the chosen directory. Saves order and result logs. |
| `boombox-record` | Inspect devices, preview or capture eligible tracks. Explicit tests really record. Keep sessions for resume. |
| `boombox-info` | Read exactly one track selected in Music. No arguments. |
| `boombox-import-file` | Inspect the current directory only. Preview before registering eligible files. |
| `boombox-import-ytdlp` | One video URL. Even previews may request network metadata. |
| `boombox-orphans` | Requires a directory. Saves diagnostics. Only interactive `--trash` moves anything. |
| `boombox-config` | Manage personal defaults and profiles. `--show` reports JSON. |
| `boombox-convert` | Preview or prepare compatible M4A (AAC/ALAC), FLAC and MP3 under converted/. |
| `boombox-writesd` | Preview eligible files and erase scope. Each actual write requires explicit terminal confirmation. |

## Output and work files

Use `--album` or `--playlist` and a name, or one of `--album-id` and `--playlist-id`. Use the IDs from a fresh listing. Ambiguous unattended requests stop. See [library operations](LIBRARY.md). `--format tsv` writes one record per occurrence with headings, ID, action and reason. Totals in seconds go to stderr. `--format json` is noninteractive. Missing values may be null. Keep machine headings, keys, enums and units intact. Parse codes and statuses independently of human diagnostics. See [environment](ENVIRONMENT.md) for private data and recovery.

## Display and personal settings

```bash
boombox-config --preferences
boombox-config --set-language en
boombox-config --playlist-album-artist "DJ Mix"
boombox-tracks --language ja --playlist "Mix"
boombox-config --clear-language
boombox-config --clear-playlist-album-artist
```

Put common options first. `--language auto|ja|en` applies to one invocation. Otherwise the saved `language` applies across profiles. Auto or no setting uses the first nonempty original `LC_ALL`, `LC_MESSAGES` or `LANG`. English locales use English. Other locales and missing translations use Japanese. macOS independently selects permission dialog languages. `--verbose` adds detail. `--quiet` reduces progress while keeping requested output, warnings, failures and approvals.

Run `boombox-config` and choose artist to set `playlist_album_artist` interactively. The initial suggestion is your Mac full name. Type your choice, including a nickname, then confirm with y. Remember that anyone with the file can read its tags. You can leave it unset for `Various Artists`. Give one settings operation per invocation.

## Personal settings

The UTF-8 file is `~/.config/boombox-tools/config.json`, with absolute `XDG_CONFIG_HOME` overriding `~/.config`. Limit 1 MiB. `--path` locates it. No creation until save. `--list` lists names, `--show [NAME]` displays a profile. `--new NAME` and `--edit NAME` ask before saving. The first becomes default. `--use NAME` switches, `--delete NAME` confirms deletion. Keep a backup before `--reset` and type RESET only to clear all settings. Back up damaged files before recovery.

`--export FILE` creates a new JSON file including personal settings. Protect it. `--import FILE` adds profiles, refuses duplicates, leaves personal preferences local and drops transferred media identifiers. Confirm `--register NAME` with REGISTER to store volume_uuid and available disk_uuid. Erasure requires fresh authorization. New names beginning with -- are rejected. Existing names stay visible.

```json
{"schema_version":1,"language":"auto","playlist_album_artist":"DJ Mix","default_profile":"HiRes","profiles":{"HiRes":{"format":"flac","passthrough":["aac","mp3"],"max_sample_rate":96000,"max_bit_depth":24,"volume":"MUSIC","order":"ascending","layout":"preserve"}}}
```

An empty default_profile selects built-ins. Overlay default or explicit `--profile NAME`, then invocation flags. Do not persist temporary overrides. Validate via `boombox-config --events --resolve --for convert` or `--for writesd`.

| Key | Contract |
| --- | --- |
| format | One `--format` or shorthand. mp3 default, aac, flac, alac. |
| passthrough | Extra copy formats, initially empty. `--passthrough aac,mp3` or none. |
| copy_only | Boolean, default false. `--copy-only` permits all compatible originals within limits. No downmix or new encode settings. |
| quality, bitrate | MP3 V0 or CBR 32/40/48/56/64/80/96/112/128/160/192/224/256/320 kbps. New AAC target 256 kbps. |
| max_bitrate | 8–9999 kbps, applicable to existing and new MP3/AAC. |
| max_sample_rate, max_bit_depth | 8000–384000 Hz, 16/24/32 bits. Unset means uncapped. |
| channels | preserve by default, stereo or exclude for multichannel. |
| volume, order, layout | writesd only. SCR-B2, ascending or descending preserve folders. shuffle implies flat. |

Conflicting targets and limits give `config.invalid` on save, transfer or use. A target alone does not cap copied files. Over-limit inputs may only use allowed conversions. Existing AAC with unknown or excessive rate is excluded under an AAC cap. New output failing the same transfer inspection fails before save. Device mismatch gives `media.changed`. Missing allocation unit or insufficient room gives `media.capacity`. See [media](SD-CARD.md).

### Take a playlist with you as one album

In a fresh directory, run either producer first.

```bash
boombox-config --playlist-album-artist "DJ Mix"
boombox-export --playlist "Mix"
boombox-record --playlist "Mix"
```

The playlist title becomes the album. The chosen compiler (default `Various Artists`) becomes album artist. Each file is marked as a compilation, disc 1 of 1 and its position out of the original count. Track artists, titles and artwork stay with each track. Original files stay untouched. Tagging does not re-encode audio. Keep the same directory and hidden state for the second step. Names stay fixed for this job. Use a fresh destination for changed order or playback bounds. No M3U8 is generated or updated. Existing lists are left alone.

See [completion state and artwork](PLAYLIST-SPEC.md).
