[English](ORPHANS-SPEC.md) / [日本語](ORPHANS-SPEC.ja.md)

# Diagnose references and manage unused files

## Scope

```bash
boombox-orphans "$media"
boombox-orphans --trash "$media"
boombox-orphans --trash --batch "$media"
```

Provide the existing media directory of the intended Music library. The first command diagnoses without editing Music or media. The other two can move approved items to Trash. No permanent deletion or database repair. Other libraries, backup applications and other users may depend on these files. Verify those references separately. A candidate is not proof that a file is disposable.

## Snapshot and decisions

Read library API entries, current Music library and all accessible playlists. Verify complete acquisition and stable identity and path data over two passes. Keep source, playlist name and ID, persistent track ID, title, album, disc and track, file location or missing state. Do not infer identity from titles, track numbers or album names. An incomplete traversal, permission denial, timeout, inconsistent response or unstable snapshot stops the operation. Do not interpret missing data as an empty library.

Check the root, volume and entry types, compare actual paths and file identities including normalized Unicode, aliases and hard links. Do not follow a symlink as a movable file or directory. Keep uncertain or protected items out of selection. Reconcile separate IDs even when they resolve to the same inode.

| Observation | Decision |
| --- | --- |
| Current library or playlist references the file | In use. A playlist-only reference still protects it. Explain the playlist and identity. |
| Stale API entry and different live ID share one file | Report the discrepancy but retain the shared file. |
| Same ID with different or unavailable locations | Report all sources and protect related files. Do not choose one automatically. |
| API-only entry | Distinguish inside, outside and unknown locations. A regular file inside the root may qualify only if neither ID nor physical file is live and other safety checks pass. |
| No reference to a regular supported audio file | Candidate in the scanned tree only. |
| Local reference missing | Record a missing path. Distinguish unavailable volumes, unknown or cloud-only locations. Never delete a registration. |
| Similar name or disc and track | Context only. Never merge or move based on this alone. |

## Folders and logs

Inspect descendants. A folder may be empty, contain only .DS_Store, or contain other non-audio material such as pictures, PDF or notes. Show contents and sizes. Keep folders with protected items, references, videos, packages or uncertain descendants. Where removable audio is the dependency, list each required number. Do not silently select missing prerequisites. Never treat the root as a candidate. Moving a folder includes the listed ancillary items.

Save an owner-only diagnosis for every run at `~/Library/Logs/boombox-tools/orphans/diagnosis-<ID>.log`. Check successful completion before allowing any move. Do not overwrite existing logs or links. The file includes time, root, run ID, all REF and KEEP records, reasons, candidates and dependencies. No upload or automatic removal. Do not post logs.

The screen shows counts, log path, grouped discrepancies, retained reasons, omissions and every selectable item with fixed number, path, reason and size. Count Music references, API-only, missing locations and location differences by distinct track ID. Count missing targets by path, in-use and held items by scanned entry and candidates by file or directory. Categories can overlap. Group a single ID with multiple discrepancies without suppressing outside paths. Unknown cloud location does not imply damage.

## Selection and cancellation

Only a terminal can authorize moves. Select comma-separated numbers and ranges such as `1,3-5`, or a/all. Invalid tokens retry without refreshing the snapshot, renumbering or repeating diagnosis. Empty effective plans return to selection. Suppress nested duplicate folder moves. Check the final list, contents, dependencies, total size and number of actual moves. Use b to reselect. Confirm with y, yes or TRASH and Return. Blank input, n, no, cancel or EOF at either stage cancels, including EOF after a partial approval. Surrounding whitespace, case and full-width letters, digits, hyphens and commas are normalized for tokens only. Raw paths remain intact.

## Moving safely

Keep Music and external programs idle. After approval acquire the import lock and create a private `trash-<ID>.jsonl` record in the same log directory. Reacquire references before moving. Strict mode also rechecks before every move. **Batch mode** uses exactly two full snapshots after approval on an unchanged run, one before moving and one afterwards, each traversing playlists twice. It can miss a new reference until after the move. A change fully undone before the final comparison can be invisible. Use strict mode if in doubt.

In both modes recheck the root and medium, parent identity, symlink substitutions, device, inode, size, modification time and folder descendants immediately before each move. Check changed sources again without changing the approved scope. Move audio first. Only after dependent audio has moved can the folder be considered. A failure or skipped prerequisite protects its parent. Keep new or changed files. Never overwrite to force a move.

Check path bindings including each symlink location, direct target, identity, relative resolution and the missing component or final file. Preserve information about broken intermediate links. A stable missing target is different from an uncheckable path. Cycles, permissions or unstable resolution block a safe comparison. Final differences, including changed links whose final file has since moved, cannot be treated as success.

Use FileManager trashItem and verify the destination. Synchronize moving and moved records per item. On Ctrl+C, SIGTERM or failure, stop and inspect the last durable record, source and actual Trash destination. An incomplete moving record does not establish the outcome. Review moved, held, failed and unprocessed counts. A final inconsistency gives an error, moved paths and recovery information. There is no automatic restoration. Recheck before retrying. Never empty Trash as a recovery step.

## Regression coverage

Check stable and changed snapshots with multiple playlists, duplicate IDs, hard links, broken/relative/chained symlinks, inaccessible paths, root or parent replacement, new descendants, interruption, partial approval, retry, log failure and missing results. Compare strict and batch order on stable data. Count reference scans separately from medium checks. Keep synthetic benchmarks, Music communication time and human waiting time separate. See [manual testing](tests/MANUAL.md) and [permissions](ENVIRONMENT.md).

No `--force` or `--yes` override is available. If you cannot inspect the final list, cancel and keep the diagnostics. Approval never covers additions made after the preview.
