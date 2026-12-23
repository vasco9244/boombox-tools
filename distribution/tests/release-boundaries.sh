#!/bin/bash
# Sourced in a subshell by release.sh. Every ref and file is a fixture.
set -euo pipefail
trap 'echo "release boundary test failed at $LINENO" >&2' ERR
private=$first_review
stage=$private/stage
original="$work/$stage/export-decisions/$(jq -r .export_control_sha256 "$private/approval")/export-compliance.json"
cp "$private/approval" original-approval
remote() { git --git-dir=service/tap.git "$@"; }
raw="$product-1.3.0-arm64.tar.gz"
bottle="$product-1.3.0.arm64_golden_gate.bottle.tar.gz"
release=service/boombox-tools-v1.3.0
mv service original-service
# Advance only the fixture validator's UTC clock, never the host clock.
export CLOCK_TEST_ROOT="$work" BASE_JQ=$(command -v jq)
sed 's/complete(\$subject\[0\];now)/complete($subject[0];(now+86400))/' \
    "$root/scripts/export-control.jq" >tomorrow.jq
! cmp -s tomorrow.jq "$root/scripts/export-control.jq" || exit 1
cat >bin/jq <<'SH'
#!/bin/bash
if [[ -e $CLOCK_TEST_ROOT/service/tomorrow && " $* " == *" --arg mode validate "* ]]; then
    echo next-day >>"$CLOCK_TEST_ROOT/service/clock"
    clock="$CLOCK_TEST_ROOT/tomorrow.jq"
    exec "$BASE_JQ" "${@/%*\/export-control.jq/$clock}"
fi
exec "$BASE_JQ" "$@"
SH
chmod +x bin/jq
hash -r
reset_fixture() {
    if [[ -d service ]];then mv service "used-$1";fi
    cp -R original-service service
    if [[ -f $original.held ]];then mv "$original.held" "$original";fi
    cp original-approval "$private/approval"
    echo "$original" >service/decision
    other=$(remote commit-tree "$initial^{tree}" -p "$initial" -m 'Same tree, different commit')
    [[ $other != "$initial" && $(remote rev-parse "$other^{tree}") == "$(remote rev-parse "$initial^{tree}")" ]]
    echo "$other" >service/other
    remote update-ref refs/tags/v1.3.0 "$initial"
}
stopped() {
    reject publish "$product" 1.3.0
    [[ $(remote_tip) == "$initial" && ! -e service/fault ]]
}
only_raw() {
    [[ -f "$release/$raw" && ! -e "$release/$bottle" && ! -e "$release/SHA256SUMS" && $(cat service/uploads) == "$raw" ]]
    jq -e '.["boombox-tools-v1.3.0"].draft==true' service/database.json >/dev/null
}
resume() {
    publish "$product" 1.3.0
    printf '%s\n' "$raw" "$bottle" SHA256SUMS | cmp - service/uploads
    [[ $(remote_tip) != "$initial" ]]
}
reset_fixture first
remote update-ref -d refs/tags/v1.3.0
stopped
remote update-ref refs/tags/v1.3.0 "$other"
stopped
remote update-ref refs/tags/v1.3.0 "$initial"
touch service/no-tag-api
stopped
rm service/no-tag-api
[[ ! -d $release ]]
touch "service/pause-$bottle"
stopped
only_raw
rm "service/pause-$bottle"
remote update-ref refs/tags/v1.3.0 "$other" "$initial"
stopped
grep -q 'unexpected published tag target: v1.3.0' rejection.log
only_raw
remote tag -a inner -m inner "$initial"
remote update-ref -d refs/tags/v1.3.0
remote -c advice.nestedTag=false tag -a v1.3.0 -m annotated inner
resume
echo 'PASS L missing, unavailable, same-tree wrong commit on initial and retry, nested annotated tag and resumed transfer'
for fault in 'sums retag' 'commit retag' 'immutable remove' 'bottle remove' 'sums remove' 'commit remove';do
    reset_fixture "${fault/ /-}"
    echo "$fault" >service/fault
    stopped
    case $fault in
        *retag) grep -q 'unexpected published tag target: v1.3.0' rejection.log ;;
        *remove) grep -q 'missing or unsafe decision' rejection.log ;;
    esac
    case $fault in
        immutable*) [[ ! -d $release ]] ;;
        bottle*) [[ -f $release/$bottle && ! -e $release/SHA256SUMS ]] ;;
        sums*) [[ ! -e service/latest && -f $release/SHA256SUMS ]] ;;
        commit*) [[ -f service/sent-tree && -e service/latest ]] ;;
    esac
    echo "PASS L/M stopped at $fault"
done
for fault in remove tomorrow; do
    reset_fixture "raw-$fault"
    echo "raw $fault" >service/fault
    stopped
    only_raw
    if [[ $fault == remove ]]; then
        [[ -f $original.held ]]
        grep -q 'missing or unsafe decision' rejection.log
    else
        [[ -s service/clock ]]
        grep -q 'stale or mismatched' rejection.log
    fi
    # A replacement decision alone does not authorize a retry.
    jq --arg f "$fault" '.reviewer=("Synthetic renewal "+$f) |
        if $f=="tomorrow" then .reviewed_at=((now+86400)|todateiso8601) |
          .references[].checked_on=.reviewed_at[0:10] else . end' "$private/assessment" > renewal
    id=$(bash "$root/scripts/export-control.sh" seal renewal "$stage")
    stopped
    only_raw
    jq --arg id "$id" '.export_control_sha256=$id' original-approval >"$private/approval"
    resume
    echo "PASS M raw only after $fault, renewed decision and approval, each attachment sent once"
done
mv service last-service
mv original-service service
rm bin/jq
