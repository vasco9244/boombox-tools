[English](README.md) / [日本語](README.ja.md)

# Distribution and acceptance

## Existing releases

Keep the existing public history. Prepare the reviewed product commit on local main with source tag `vX.Y.Z`. Retain the previous Formula until assets are verified. The distribution tag `boombox-tools-vX.Y.Z` belongs to the same product commit. Never publish development branches, approval records or private evidence. Do not recreate the initial history on an update. For historical 1.0.1 setup only, `scripts/prepare-initial-history.sh` takes a new absolute directory and does not push or tag.

## Local candidate

Use the clean numeric output from [build verification](../BUILD-SPEC.md). Set CI_DIR to that directory, ISOLATED_BREW to a separate installation outside normal PATH and CANDIDATE to a new private destination. Keep a separate cache and test home.

```bash
bash distribution/scripts/build-release-candidate.sh "$PWD" "$CI_DIR" "$ISOLATED_BREW" "$CANDIDATE"
bash distribution/tests/release-builder.sh
bash distribution/tests/release.sh
```

These tests simulate releases offline. Check raw archive, final bottle, embedded Formula, receipt, SBOM, integrity, relocatability, signatures and URLs. Never retag old bytes as new. Keep the exact tested archive and final Formula. Developer previews cannot be substituted for numeric release verification.

## Isolated Homebrew

Use a dedicated installation with matching dependencies. Check name collisions, the origin and trust scope of the tap, clean installation, upgrade from the previous version, reinstall, inspection and removal. Compare actual keg contents to the expanded payload and check 10 public links, both help languages and all 10 localized permission keys. Run brew test. EVIDENCE must be new and PORT reserved for the fixture.

```bash
bash distribution/tests/test-release-homebrew.sh --installed "$ISOLATED_BREW" "$EVIDENCE" "$PORT" "$CANDIDATE"
```

Use tests from the source revision in the installed manifest. Keep mp3_peak.log, mp3_peak_failures.log, mp3_input.log, aac.log and conversion_integrity.log for clipping, malformed streams, input replacement, unchanged AAC/MP3, packet truncation, high sample rates and missing frames. Exercise synthetic export, recording and conversion on that installation. Use only converted/ on a fresh exFAT image with a unique label and verified mount source. Never touch attached hardware. Verify actual copy order and all bytes. Retain evidence separately. Anonymous public download and install must still be checked after publication.

## Acceptance

Record commit, sha256 and bottle_sha256 in private acceptance.json. Require matching numeric version, revision, archive bytes and automated passed result.

- For [manual tests](../tests/MANUAL.md) record method manual (optional for historical data), manual accepted, tested_at and checks including library, convert and write-sd. Only record what was actually exercised.
- With explicit owner acceptance by review only, set method review, decision accepted, owner_approved true, accepted_at in UTC ISO 8601 seconds ending Z and version. Leave manual unverified in both records. Omit hardware checks and list outstanding coverage in untested.
- Keep review.md alongside the record with the full reviewed revision. Include review.commit, document sha256 and verdict passed. Check ancestry and full diff. Record diff_checked true and diff_sha256 of `git diff --no-ext-diff --no-textconv --binary --no-renames REVIEW_SHA PRODUCT_SHA`. Hash numeric verification.json as verification_sha256. Require revalidation results passed for dev_ci, numeric_ci, distribution, fresh, upgrade and virtual_media.

## Publication controls

Inspect files, branches, tags, license, source history and attachments of `vasco9244/boombox-tools`. Exclude private data, audio, tokens and internal records. Rebuild and revalidate after any source change. Keep corresponding source available for the same period as the binaries. Test anonymous download including build and installation scripts, Formula template and license.

Use `distribution/scripts/publish-release.sh prepare` for private review.json, assets and approval material. Verify the exact hashes. Review the English then Japanese notes for changes, installation, upgrade, compatibility, risks and source links. Require separate feature/rights and disclosure approvals. Check public ancestry, target, Formula parent and release immutability. Only explicitly authorized publication may use `--publish`.

Start from main at the product tag. Release the raw archive, final bottle and SHA256SUMS. Do not change Latest on a draft. Verify anonymous retrieval before updating only Formula/boombox-tools.rb. Never replace a tag or asset. On retry a single direct Formula-only child is permissible only when its regular file is identical to the approved regenerated Formula. Other changes or extra commits require a stop. Verify tags, public install and checksums before closing any related issues.

## Private development check

For a clean local development package, run the same builder with the verified `VERSION-dev` delivery and an unused dedicated prefix. To test the development bottle on a separate receiver, put `--development` before `--installed` in the lifecycle command. For an upgrade, supply the earlier numeric candidate before the development candidate. Only the last argument may be a development build and it must match the current VERSION with the -dev suffix. The test uses temporary local HTTPS and Git fixtures. Neither check publishes anything. Repeat with the verified numeric candidate and without `--development` for release acceptance.
