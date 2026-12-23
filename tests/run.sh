#!/bin/bash
set -euo pipefail
unset LC_ALL
export LC_MESSAGES=ja_JP.UTF-8
root="$(cd "$(dirname "$0")/.." && pwd -P)"
export BOOMBOX_TEST_PACKAGE="${BOOMBOX_TEST_PACKAGE:-$root/build/dev-current}"
[[ -f $BOOMBOX_TEST_PACKAGE/manifest.json ]] || { echo 'Run bash scripts/ci.sh first' >&2; exit 1; }
mkdir -p "$root/build/tests"
supervisor_dir="$(mktemp -d "$root/build/tests/supervisor.XXXXXXXX")"
export XDG_CONFIG_HOME="$supervisor_dir/config"
trap 'rm -rf -- "$supervisor_dir"' EXIT
swiftc -swift-version 5 -O "$root/tests/supervisor.swift" -o "$supervisor_dir/native-io"
failed=0
run_suite() {
    local code=0 limit=300
    # Includes initial native app builds and codesigning.
    if [[ "$1" == test_native_apps || "$1" == test_events || "$1" == test_event_review || "$1" == test_event_media ]]; then limit=900; fi
    printf '\n=== %s (timeout %ss) ===\n' "$1" "$limit"
    if [[ $1 == test_playlist_output ]]; then
        # Exercise the documented mobile kit command from an English shell.
        LC_ALL=en_US.UTF-8 "$supervisor_dir/native-io" run "$limit" /bin/bash "$root/tests/$1.sh" \
            --evidence "$supervisor_dir/mobile" || code=$?
    else
        "$supervisor_dir/native-io" run "$limit" /bin/bash "$root/tests/$1.sh" || code=$?
    fi
    case "$code" in
        0) printf 'SUITE PASS %s\n' "$1" ;;
        130|143) exit "$code" ;;
        *) printf 'SUITE FAIL %s (exit %s)\n' "$1" "$code" >&2; failed=$((failed + 1)) ;;
    esac
}
for name in audio_conversion profiles cover audio_media import_foundation music_bridge file_import video_swift video_download video_lifecycle supervisor generation commands save sd_commands recursive_conversion mp3_peak mp3_peak_failures mp3_input aac conversion_integrity native_apps record_audio flat_output compilation playlist_output playlist_recovery readme_profiles orphan_references orphan_tree orphans album_reconciliation collection_workflow source_format package_audio package language public_archive public_release events event_review event_media; do
    run_suite "test_$name"
done
if [[ "$failed" != 0 ]]; then
    printf 'SUMMARY 回帰テスト失敗: %dスイート\n' "$failed" >&2
    exit 1
fi
printf 'SUMMARY 全回帰テスト成功\n'
