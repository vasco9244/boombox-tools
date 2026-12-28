#!/bin/bash
# Exercise the real runner and promotion gate in an isolated copy. No device,
# product, external service or production switch for forcing a test outcome.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
tmp=$(mktemp -d "${TMPDIR:-/private/tmp}/preflight-tests.XXXXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf -- "$tmp"' EXIT
mkdir "$tmp"/{tests,bin,pkg}
export BOOMBOX_TEST_PACKAGE="$tmp/pkg" PATH="$tmp/bin:$PATH"
touch "$tmp/pkg/manifest.json"
cd "$tmp"
cp "$here/run.sh" tests/
sed 's/^suites=.*/suites=(aac orphan_tree event_media independent)/' "$here/regression.sh" > tests/regression.sh
cat > bin/swiftc <<'MOCK'
#!/bin/bash
set -eu
while [[ $1 != -o ]]; do shift; done
printf '%s\n' '#!/bin/bash' '[[ $1 == run ]] || exit 1' 'shift 2' 'exec "$@"' > "$2"
chmod +x "$2"
MOCK
chmod +x bin/swiftc
cat > tests/probe.sh <<'MOCK'
set -eu
echo "$1" > "$2.stage"
echo PASS > "$2.cleanup"
case " $BLOCK " in *" $1 "*) echo "Missing $1" > "$2.blocked"; exit 77 ;; esac
if [[ $FAULT == "$1" ]]; then exit 1; fi
MOCK
for item in aac orphan_tree event_media independent; do
    cat > "tests/test_$item.sh" <<'MOCK'
set -eu
name=${0##*/}
echo "$name $*" >> "$BOOMBOX_EVIDENCE/called"
if [[ $FAULT == "$name" ]]; then echo "SUITE PASS $name"; exit 1; fi
if [[ $FAULT == crash && $name == test_aac.sh ]]; then exit 77; fi
if (($#)); then touch "$BOOMBOX_PARTIAL_DONE"; exit 77; fi
MOCK
done
run_case() {
    local id=$1 want=$2 blocked=$3 failed=$4 rc=0
    export BLOCK=$5 FAULT=$6 BOOMBOX_EVIDENCE="$tmp/$id"
    mkdir "$id"
    report="$BOOMBOX_EVIDENCE/regression"
    bash tests/run.sh > "$id/run.log" 2>&1 || rc=$?
    [[ $rc == "$want" ]] || { cat "$id/run.log"; exit 1; }
    jq -e --argjson rc "$rc" --argjson b "$blocked" --argjson f "$failed" '
        .inventoryValid and .suites=={PASS:(4-$b-$f),BLOCKED:$b,FAIL:$f} and
        .status==(["PASS","FAIL","BLOCKED"][$rc]) and .eligible==($rc==0) and
        all(.results[]; if .status=="PASS" then .untested=="" else
            (.stage!="" and .reason!="" and .untested!="" and .retry!="") end)
    ' "$report/summary.json" >/dev/null
    grep -q '^test_independent.sh ' "$id/called"
    local verified=0
    bash tests/regression.sh verify "$report" || verified=$?
    if (( (rc == 0) != (verified == 0) )); then
        echo "$id: run exit=$rc, verify exit=$verified" >&2
        exit 1
    fi
    printf 'PASS %s exit=%s ' "$id" "$rc"
    jq -c '{status,checks,suites,eligible}' "$report/summary.json"
}
run_case normal 0 0 0 '' ''
printf '%s\n' 'test_aac.sh ' 'test_orphan_tree.sh ' 'test_event_media.sh ' 'test_independent.sh ' > expected
cmp expected normal/called
run_case low 2 1 0 aac44100 ''
grep -Fxq 'test_aac.sh --without-aac44100' low/called
run_case high 2 1 0 aac48000 ''
grep -Fxq 'test_aac.sh --without-aac48000' high/called
run_case decode 2 1 0 adts ''
grep -Fxq 'test_orphan_tree.sh --without-adts' decode/called
run_case media 2 1 0 exfat ''
if grep -q event_media media/called; then exit 1; fi
run_case together 2 3 0 'aac44100 aac48000 adts exfat' ''
grep -Fxq 'test_aac.sh --without-aac44100 --without-aac48000' together/called
run_case mismatch 1 0 1 '' test_aac.sh
run_case abnormal 1 0 1 '' crash
run_case probe_error 1 0 1 '' adts
run_case mixed 1 1 1 'aac48000 exfat' test_aac.sh
run_case partial_error 1 0 1 aac44100 crash
run_case recovered 0 0 0 '' ''
cmp normal/called recovered/called
[[ $(wc -l < recovered/called) -eq 4 ]] || exit 1
cp "$report/results.jsonl" saved
for change in 'del(.[-1])' '.+[.[-1]]' '.[0].cleanup="FAIL"' '.[-1].exit=124'; do
    jq -sc "$change | .[]" saved > "$report/results.jsonl"
    if bash tests/regression.sh verify "$report"; then exit 1; fi
done
echo 'PASS incomplete, duplicate, cleanup failure and inconsistent exit rejected'

# Exercise the real EXIT trap with fake disk commands in a private copy.
for script in probe image_identity; do
    sed -e 's|/usr/bin/hdiutil|fake-image|g' -e 's|/usr/sbin/diskutil|fake-disk|g' \
        "$here/$script.sh" > "tests/$script.sh"
    if grep -E 'hdiutil|diskutil' "tests/$script.sh"; then exit 1; fi
done
cat > bin/fake-image <<'MOCK'
#!/bin/bash
set -eu
case $1 in
    create)
        if [[ $FAULT == create ]]; then exit 1; fi
        touch "${!#}" ;;
    attach)
        printf '%s\n' "$5" > "$TMPDIR/mount-name"
        printf '%s\n' "$6" > "$TMPDIR/attached"
        case $FAULT in
            attach) exit 1 ;;
            interrupt) kill -TERM "$PPID" ;;
        esac ;;
    info)
        if [[ ! -e $TMPDIR/attached ]]; then echo '{"images":[]}'; exit 0; fi
        jq -n --arg img "$(<"$TMPDIR/attached")" --arg m "$(<"$TMPDIR/mount-name")" '
          {images:[{"image-path":$img,"system-entities":[{"dev-entry":"/dev/disk991s1","mount-point":$m}]}]}' ;;
    detach)
        [[ $3 == /dev/disk991s1 ]] || exit 1
        echo "$3" >> "$TMPDIR/detached"
        [[ $FAULT != detach ]] || exit 1
        rm "$TMPDIR/attached" ;;
    *) exit 1 ;;
esac
MOCK
printf '%s\n' '#!/bin/bash' 'echo "{\"DeviceNode\":\"/dev/disk992s1\"}"' > bin/fake-disk
chmod +x bin/fake-image bin/fake-disk
for fault in create attach interrupt identity detach; do
    export FAULT="$fault" TMPDIR="$tmp/$fault"
    mkdir "$TMPDIR"
    rc=0
    bash tests/probe.sh exfat "$TMPDIR/probe" > "$TMPDIR/log" 2>&1 || rc=$?
    expected=1 cleanup=PASS
    case $fault in
        create|attach) expected=77 ;;
        interrupt) expected=143 ;;
        detach) cleanup=FAIL ;;
    esac
    [[ $rc == "$expected" && $(<"$TMPDIR/probe.cleanup") == "$cleanup" ]] || { cat "$TMPDIR/log"; exit 1; }
    if [[ $fault != create ]]; then [[ $(<"$TMPDIR/detached") == /dev/disk991s1 ]] || exit 1; fi
    if [[ $cleanup == PASS ]]; then
        [[ ! -e $TMPDIR/attached && -z $(find "$TMPDIR" -name 'boombox-probe.*' -print) ]] || exit 1
    else
        [[ -f $TMPDIR/attached && -f $(<"$TMPDIR/attached") ]] || exit 1
    fi
    echo "PASS exfat $fault exit=$rc cleanup=$cleanup"
done
