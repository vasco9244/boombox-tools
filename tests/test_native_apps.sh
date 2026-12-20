#!/bin/bash
set -euo pipefail
work=$(mktemp -d "${TMPDIR:-/tmp}/native-tests.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
for kind in export record tracks; do
    "$BOOMBOX_TEST_PACKAGE/bin/boombox-$kind" --self-test </dev/null
    echo "PASS native self-test: $kind"
done
code=0
"$BOOMBOX_TEST_PACKAGE/bin/boombox-record" --resume "$work/missing-session" >"$work/out" 2>"$work/err" || code=$?
[[ $code == 1 ]] || exit 1
grep -Fq '再開情報を読めません' "$work/err"
grep -Fq 'JSONファイル' "$work/err"
! grep -q '初回の' "$work/err"
