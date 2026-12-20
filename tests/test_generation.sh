#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
work=$(mktemp -d "$root/build/tests/build-failure.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
mkdir "$work/mock" "$work/previous"
echo preserved > "$work/previous/proof"
cat > "$work/mock/bash" <<'SH'
#!/bin/bash
echo partial > "$2/intermediate"
if [[ $FAIL_MODE == interrupt ]]; then kill -TERM "$PPID"; exit 143; fi
exit 23
SH
chmod 755 "$work/mock/bash"
for mode in failure interrupt; do
    code=0
    FAIL_MODE=$mode PATH="$work/mock:$PATH" /bin/bash "$root/scripts/build-package.sh" "$work/next" || code=$?
    if [[ $mode == failure ]]; then [[ $code == 23 ]]; else [[ $code == 143 ]]; fi
    [[ ! -e $work/next && -z $(find "$work" -name '.build.*' -print) ]] || exit 1
done
if /bin/bash "$root/scripts/build-package.sh" "$work/previous"; then exit 1; fi
[[ $(cat "$work/previous/proof") == preserved ]] || exit 1
