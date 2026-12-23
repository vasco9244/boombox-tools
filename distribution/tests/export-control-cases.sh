#!/bin/bash
# Sourced only by the offline transport test. Use a local bare Git for the source push.
control="$root/scripts/export-control.sh"
approved=$(jq -er '.export_control_sha256' "$private/approval")
decision="$stage/export-decisions/$approved"
cp "$private/approval" approved
cp "$decision/export-compliance.md" original
: > service/calls
export FIXTURE_GIT=$(command -v git) FIXTURE_SERVICE="$work/service"
cat >bin/git <<'SH'
#!/bin/bash
set -eu
if [[ $1 == -C && $3 == -c && $5 == push ]];then
    echo push >>"$FIXTURE_SERVICE/calls"
    [[ $6 == --atomic && $7 == --no-follow-tags && $8 == --recurse-submodules=no && $9 == origin && $# == 11 ]]
    exec "$FIXTURE_GIT" -C "$2" push --atomic --no-follow-tags "$FIXTURE_SERVICE/tap.git" "${10}" "${11}"
fi
if [[ $1 == -C && $3 == push && $4 == -q && $5 == "$FIXTURE_SERVICE/tap.git" && $6 == HEAD:main && $# == 6 ]];then
    exec "$FIXTURE_GIT" "$@"
fi
for arg in "$@";do if [[ $arg == push ]]; then exit 88; fi;done
exec "$FIXTURE_GIT" "$@"
SH
chmod 700 bin/git
hash -r
git -C tap tag v2.0.0
push_source() {
    bash "$root/scripts/publish-release.sh" --push-source "$work/$product" "$stage" "$private/approval" "$work/tap"
}
refuse_before_send() {
    reject publish "$product" 2.0.0
    reject push_source
    [[ ! -s service/calls ]]
}
reject bash "$control" seal "$private/assessment" "$stage"
cmp original "$decision/export-compliance.md"
reject bash "$control" private tap
jq 'del(.export_control_sha256)' approved >"$private/approval"
refuse_before_send
cp approved "$private/approval"
for f in "$decision"/export-compliance.{json,md}; do
    mv "$f" held
    refuse_before_send
    ln -s "$work/held" "$f"
    refuse_before_send
    rm "$f"
    echo changed > "$f"
    chmod 400 "$f"
    refuse_before_send
    mv -f held "$f"
done
for change in '.version="1.2.0"' '.commit=("a"*40)' '.raw_sha256=("0"*64)' '.bottle_sha256=("0"*64)' \
    '.formula_sha256=("0"*64)' '.kind="暫定"' '.status="要追加確認"' '.confirmed=false' '.open_items=["unresolved"]' \
    '.findings.initial.reason="　 "' 'del(.findings.ear)' '.findings.crypto.decision="要追加確認"' \
    '.procedures.us_notice.status="保留"' '.procedures.us_report.status="完了"' '.procedures.jp_license.status="必要"' \
    '.references.scope.checked_on="2000-01-01"' 'del(.references.github)' '.facts.sbom=""' \
    '.free_public=false' '.source_and_build_publication=false' '.reviewer=""' '.conclusion=" "' \
    '.findings.japan.decision="規制非該当"' '.reviewed_at="2000-01-01T00:00:00Z"';do
    jq "$change" "$private/assessment" > altered
    bind "$private" altered
    refuse_before_send
done
cp approved "$private/approval"
for a in "$stage/assets/"*.tar.gz;do
    mv "$a" held
    echo different > "$a"
    refuse_before_send
    mv -f held "$a"
done
# An explicit owner approval remains necessary on the very first transfer.
for field in features_approved information_approved;do
    jq --arg key "$field" '.[$key]=false' approved > "$private/approval"
    refuse_before_send
done
cp approved "$private/approval"
git clone -q tap leak
cp "$decision/export-compliance.json" leak/unrelated.txt
git -C leak add unrelated.txt
git -C leak commit -qm 'Synthetic leak'
git -C leak rm -q unrelated.txt
git -C leak commit -qm 'Removal'
(
    source "$root/scripts/publish-release.sh"
    tap=leak
    if (check_history HEAD) >"$work/history-check.log" 2>&1; then exit 1; fi
    grep -q "private marker" "$work/history-check.log"
    touch leak/export-compliance.md
    git -C leak add -f export-compliance.md
    git -C leak commit -qm 'Synthetic name only'
    if (check_history HEAD) >"$work/history-check.log" 2>&1; then exit 1; fi
    grep -q "private record" "$work/history-check.log"
)
[[ ! -s service/calls ]]
push_source
[[ $(cat service/calls) == $'push\ngh' && $(git --git-dir=service/tap.git rev-parse v2.0.0) == "$initial" ]]
echo 'PASS pre-transfer export controls: binding, missing evidence, dates, required actions, private files and original approvals'
