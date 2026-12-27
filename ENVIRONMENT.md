[English](ENVIRONMENT.md) / [日本語](ENVIRONMENT.ja.md)

# Environment and permissions

Apple Silicon, macOS 27 or later. The package includes prebuilt commands and signed helpers. Homebrew manages FFmpeg (including ffprobe) and yt-dlp. See [building](BUILD-SPEC.md).

## When access is needed

macOS selects the permission language. Check the requester and purpose. Deny unexpected prompts. Leave system protections enabled. A changed ad-hoc signature may require new consent.

| Operation | Resources and purpose |
| --- | --- |
| tracks | Library titles and ordering. Apple Events checks current album membership and metadata in Music. |
| export | Library order, source locations and protection. Music metadata and artwork. Local read and destination write. Cloud-only and protected files cannot simply be copied. |
| record | Library and automation for selection and playback. System audio capture for Music only. No microphone or audio device changes. |
| imports | Input, media directory, Music tracks and playlists. Video metadata can require network access even in previews. Browser options use that browser’s login. |
| orphans | Library, Music tracks and playlist references before diagnosis and moves. Media files, private logs under `~/Library/Logs/boombox-tools/orphans/`. Moving to Trash requires interactive approval. |
| convert | Read the source tree. Write temporary files and `converted/` in it. |
| writesd | Read the volume and removable media. Use a disk image for name checks. Cancel before approving erasure. |

## Protect working data

Preserve identifiers in comments, session state, protected folders and locks. Registration uses markers starting with `boombox-tools:`. Reimporting a track without one may create a duplicate. Check before committing.

Imports and cleanup coordinate under `~/Library/Application Support/boombox-tools/`. Keep `import-file/sessions/` and `import-ytdlp/sessions/` there. Recording locks live in `~/Library/Caches/boombox-tools/`. Preserve destination `.boombox-export-<UUID>` and `.boombox-record-<UUID>` work areas and playlist records. Resume from the matching format 3 `record-session-<UUID>.json`. Other formats stop without rewriting.

Logs, order lists and sessions include names, paths and ranges. Report only relevant counts and sanitized errors. Keep cookies and credentials out of version control.

For example, `boombox-tracks --help` requests English help without opening Music. It cannot change macOS privacy dialogs, reset consent or authorize an operation. If the requested helper and purpose are unexpected, stop and verify the installed path and version.
