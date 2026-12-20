#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
mkdir -p "$root/build/tests"
work="$(mktemp -d "$root/build/tests/commands.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
cd "$work"
export HOME="$work/home"
mkdir -p "$HOME"
expect() {
    local expected="$1" code=0
    shift
    "$@" || code=$?
    if [[ "$code" != "$expected" ]]; then printf 'FAIL expected %s got %s: %s\n' "$expected" "$code" "$*" >&2; exit 1; fi
}
for command in "$BOOMBOX_TEST_PACKAGE"/bin/*; do
    case "$(head -1 "$command")" in *zsh*) /bin/zsh -n "$command";; *) /bin/bash -n "$command";; esac
    "$command" --help > help.txt
    [[ -s help.txt ]]
done
printf 'PASS command syntax and help\n'
expect 2 "$BOOMBOX_TEST_PACKAGE/bin/boombox-info" --invalid
# Keep the packaged parser, but remove the only call into Music.
sed 's|/usr/bin/osascript|./selection-response|' "$BOOMBOX_TEST_PACKAGE/libexec/boombox-info" > info
grep -q './selection-response' info
if grep -q osascript info; then exit 1; fi
cat >selection-response <<'MOCK'
#!/bin/bash
cat response
exit "$MOCK_STATUS"
MOCK
chmod +x selection-response
export MOCK_STATUS=0
printf 'OK\nname: Fixture\nlocation: N/A\n' > response
expect 0 /bin/zsh info > selected
printf 'name: Fixture\nlocation: N/A\n' | cmp - selected
printf 'ERROR\nname: N/A\n' >response
expect 1 /bin/zsh info >selected
grep -Fx 'name: N/A' selected
printf 'OK\n' >response
expect 1 /bin/zsh info
: >response
expect 1 /bin/zsh info
MOCK_STATUS=1 expect 1 /bin/zsh info
echo 'PASS selection, partial metadata, empty or failed response'
# No Music access: invalid import CLI arguments must be rejected before bridge invocation.
expect 2 "$BOOMBOX_TEST_PACKAGE/bin/boombox-import-file" --invalid
expect 2 "$BOOMBOX_TEST_PACKAGE/bin/boombox-import-ytdlp" --invalid
expect 2 "$BOOMBOX_TEST_PACKAGE/bin/boombox-import-ytdlp" --resume https://example.invalid/video
printf 'PASS generated importer compilation and argument rejection\n'
