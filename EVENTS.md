[English](EVENTS.md) / [日本語](EVENTS.ja.md)

# Interoperability in 1.4.0

Start a command with an argument array. Query `--capabilities` alone for command, version, commit, schemas and supported events. This needs no settings writes, permission checks, media, application launch or network. Do not guess earlier capabilities.

For a supported command with `--events` first, retired language options and conflicting or repeated `--quiet` / `--verbose` still produce `started`, `error` and exactly one `result`. The operation is `invalid`, the code and reason are `usage.invalid` and the exit status is 2.

## Supported operations

Prefix names with `boombox-`. Each command supports help and version. Only the operations below stream. Check [permissions](ENVIRONMENT.md) before live work.

| Command | Stream operation | Constraints |
| --- | --- | --- |
| tracks | selection | One collection. No --list or --format. Library and Music reconciliation, ffprobe where needed, no playback. |
| config | list, show, resolve, validate, check-medium | Read only. Only medium checks require diskutil. Registration and edits stay interactive. |
| export | plan, export | Music verification, FFmpeg/ffprobe. Saves order, logs and audio on execution. |
| record | plan, test, record, resume | Capture audio directly from Music only. The test plays and records a sample. Music settings are restored when possible. |
| convert | plan, convert | Source and temporary staging access required even for preview. |
| writesd | plan | Requires --dry-run. No authorization, deletion or copying through events. |

info reads a selected track. Both imports may change Music and video imports may access the network. orphans creates a diagnostic log and requires interactive permission for moves. These four commands do not stream.

## Calls

Place `--events` first, optionally adjacent to common display flags. Use separate arguments. For profile resolution prefer explicit `--for convert` or `--for writesd`. Without it, medium or order implies writing, otherwise conversion. Validate a profile before saving with `--validate NAME [--editing OLD | --duplicate OLD] JSON`. Treat existing names and device identifiers as part of the operation. Do not invent identifiers or silently replace unavailable defaults.

If a saved profile name starts with `--`, `boombox-config --events --list` and `--events --show` report `config.name` and exit 2 without changing the file. Back up `config.json`, correct the name in `profiles` and update any matching `default_profile` before retrying.

```sh
boombox-tracks --events --playlist "Mix"
boombox-export --events --dry-run --album "Mix"
boombox-record --events --dry-run --playlist "Mix"
boombox-config --events --resolve --for convert --dry-run --format aac
boombox-config --events --resolve --for writesd --dry-run --format aac --shuffle
boombox-config --events --validate Player '{"format":"flac","volume":"MUSIC"}'
boombox-convert --events --dry-run --format aac
(cd converted && boombox-writesd --events --dry-run --format aac)
```

## Receiving events

Keep [single responses](CLI-v1.schema.json) separate from [stream records](CLI-v2.schema.json). Product, transport, configuration and session versions are independent. Breaking changes require a protocol change. Ignore unknown optional fields.

Drain stdout and stderr concurrently. Split bytes at LF before decoding UTF-8 without a BOM. Preserve embedded U+FEFF. Keep paths and titles local. Each line is an object. Check schema_version, command, run_id (UUID), contiguous seq from one, type and data. Never parse human stderr to decide success.

- started names the operation. progress provides stage, completed, total and unit (items, tracks, seconds or bytes). Null total is unknown, zero is empty. Track liveness separately from work completed. Use stage denominators. Never average percentages. stop_requested does not imply termination.
- plan describes selection, settings, media, totals or actions. settings reports a query. entry distinguishes erase and retain. verification reports attempt, total samples across channels, overshoots and peak dBFS (null for silence).
- item_finished carries run-local item_id, one-based ordinal, state and reason_code. artifact describes actual path, kind, verified and available source and SHA-256.
- For convert, output_format describes the candidate format. With copy_only it equals input_format even for excluded items, regardless of the configured format. An excluded item has action=exclude, state=excluded, no target path and no artifact.
- warning and error carry code, message, retryable, details and applicable item_id. A track ordinal is a one-based integer. Conversion failures include source, and target, format and integer sample_rate_hz where available. Show unrecognized codes with their explanation and stop automation. Check permissions and ownership for permission.denied, tools and PATH for tool.missing. Translate display_key separately, e.g. progress.inspect or warning.artwork.unavailable.
- Expect exactly one final result on controlled exit. Match counts against item_finished, artifacts against emitted files, effects against logs, sessions, settings restoration or media and summary against the operation. Match status (success, partial, failed or cancelled), reason and exit_code to the process. SIGINT gives sigint/130, SIGTERM sigterm/143. Machine cancellation uses user_cancel/cancelled/130. Interactive writesd cancellation exits zero without changes.
- Missing final output, malformed documents, contradictory counts, incompatible operations, unexpected EOF or process mismatches leave the result unconfirmed. Preserve evidence, recheck actual files and never retry destructive work automatically.

## Joining steps

1. Check versions and capabilities of each tool. Match planned and actual IDs, ranges and counts. A stable selection identifies ordered occurrences across processes. Never reuse a run-local item_id. Reselect if signatures change.
2. Count verified full-length output only once per occurrence across saved and matched. Samples count as seconds and zero completed tracks. Artwork warnings alone do not invalidate audio. For playlist_layout compilation, playlist_count and playlist_ordinals reflect tagged completions. No M3U8 effect is emitted. Historical 1.2 streams may contain m3u8. For session 3 use remaining work after resume_check. If settings_restore fails retain audio and check settings manually.
3. Conversion proceeds from discover through inspect and names to plan or convert and verify. encode, copy, exclude and unknown are decisions. Planning cannot guarantee a successful encode. Distinguish empty, all_excluded and all_existing. Only forward verified audio saved in this run. Compare source, target, byte count and SHA-256. Exclude existing, failed, sample, playlist and unverified outputs.
4. Check the complete write preview, paths, counts, digests, device and erase scope. Unrelated files or unmatched outputs stop the handoff. Approval always belongs to the actual terminal session.

## Example records



```jsonl
{"command":"boombox-config","data":{"display_key":"started.list","operation":"list"},"run_id":"00000000-0000-4000-8000-000000000001","schema_version":"2.0","seq":1,"type":"started"}
{"command":"boombox-config","data":{"default_profile":"","display_key":"settings","medium_status":"unregistered","overrides":{},"profiles":{},"registered":false,"resolved":{"channels":"preserve","copy_only":false,"dry_run":false,"format":"mp3","layout":"preserve","order":"ascending","passthrough":[],"profile":"","quality":"V0","volume":"SCR-B2"},"selection":"builtin"},"run_id":"00000000-0000-4000-8000-000000000001","schema_version":"2.0","seq":2,"type":"settings"}
{"command":"boombox-config","data":{"artifacts":[],"counts":{},"display_key":"result.completed","effects":[],"exit_code":0,"reason":"completed","status":"success","summary":{}},"run_id":"00000000-0000-4000-8000-000000000001","schema_version":"2.0","seq":3,"type":"result"}
```

```jsonl
{"command":"boombox-config","data":{"display_key":"started.validate","operation":"validate"},"run_id":"00000000-0000-4000-8000-000000000002","schema_version":"2.0","seq":1,"type":"started"}
{"command":"boombox-config","data":{"code":"config.name","details":{},"display_key":"error.config.name","message":"[config.name] Check the name.","retryable":false},"run_id":"00000000-0000-4000-8000-000000000002","schema_version":"2.0","seq":2,"type":"error"}
{"command":"boombox-config","data":{"artifacts":[],"counts":{},"display_key":"result.config.name","effects":[],"exit_code":2,"reason":"config.name","status":"failed","summary":{}},"run_id":"00000000-0000-4000-8000-000000000002","schema_version":"2.0","seq":3,"type":"result"}
```

### Inspecting a proposed operation

Use `boombox-config --events --show Radio` to inspect the named profile. Use `boombox-config --events --check-medium --profile Radio` for the current binding. Never treat a missing or mismatched device as registered. For a recording subset, `boombox-record --events --dry-run --from 3 --limit 2 --playlist "Mix"` retains the original occurrence positions. The complete playlist count can exceed both selected rows and eligible recordings. Check pending, previously matched and newly saved items separately before advancing.
