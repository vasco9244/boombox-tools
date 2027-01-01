#!/bin/bash
# Use a new isolated Mix catalog, Player as default and an empty work area.
set -euo pipefail
b=$1 p=$2
test -n "${BOOMBOX_FIXTURE:-}"
"$b" --capabilities | jq -e '.fixtures' >/dev/null
mkdir "$p";mkdir "$p"/{a,b,c}
stage(){
  "$b" write Mix --stage --format json >"$p/$1"
  id=$(jq -er '.prepared_id' "$p/$1")
  dir=$(jq -er '.work+"/"+.run_id' "$p/$1")
  (cd "$dir";shasum -a 256 output-*) >"$p/$1.sha"
  test "$(wc -l <"$p/$1.sha")" -eq 3
}
valid(){
  "$b" write --prepared "$id" --stage --dry-run --format json >"$p/check-$1"
  jq -e --arg id "$id" '.can_retry and .prepared_id==$id and .converted==0' "$p/check-$1"
  (cd "$dir";shasum -a 256 -c "$p/$1.sha")
}
invalid(){
  if "$b" write --prepared "$id" --stage --dry-run --format json >"$p/bad-$1";then exit 1;fi
  jq -e '(.can_retry|not) and .next_action=="prepare" and .reason=="preparation.changed"' "$p/bad-$1"
}
stage terminal
term=$id td=$dir
export BOOMBOX_GUI_SESSION=$(uuidgen)
stage one
for target in a b c;do
  "$b" config output "$p/$target" --format json | jq -e --arg id "$id" '.ready_ids==[$id]'
  valid one
done
"$b" config profile Player mp3 - album ascending --format json >"$p/same"
"$b" config profile Other aac --format json >"$p/other"
valid one
"$b" write --prepared "$id" --discard --format json >"$p/selection"
test ! -e "$dir"; invalid selection
stage two
"$b" config default Other --format json >"$p/change"
"$b" config default Player --format json >"$p/restore"
test ! -e "$dir"; invalid profile
stage three
"$b" config profile Player aac --format json >"$p/edit"
test ! -e "$dir"; invalid edited
"$b" config profile Player mp3 --format json >"$p/restore2"
stage four
printf foreign >>"$dir/output-1.mp3"
mv "$dir/output-2.mp3" "$p/foreign"
ln -s "$p/foreign" "$dir/output-2.mp3"
shasum -a 256 "$dir/output-1.mp3" "$p/foreign" >"$p/protected"
invalid modified
"$b" config staging end --format json |jq -e '.cleanup_pending==2'
shasum -a 256 -c "$p/protected"
[[ -L $dir/output-2.mp3 && ! -e $dir/output-0.mp3 ]]
stage missing
mv "$dir/output-1.mp3" "$p/missing-file"
invalid missing
"$b" config staging end --format json >"$p/end1"
stage live
bash -c 'export BOOMBOX_GUI_SESSION=$(uuidgen); "$1" write Mix --stage --format json >"$2"; echo done' test "$b" "$p/dead"
dead=$(jq -er '.work+"/"+.run_id' "$p/dead")
test -d "$dead"
"$b" config staging start --format json |jq -e '.discarded_sets==1'
test ! -e "$dead"; valid live
"$b" config staging end --format json |jq -e '.discarded_sets==1'
test ! -e "$dir"
unset BOOMBOX_GUI_SESSION
# A different owner's settings and shutdown must not remove terminal files.
id=$term dir=$td
valid terminal
"$b" write --prepared "$id" --discard --format json >"$p/terminal-end"
test ! -e "$dir"
stage standalone
BOOMBOX_GUI_SESSION=$(uuidgen) "$b" config staging end --format json >"$p/end2"
valid standalone
"$b" write --prepared "$id" --output "$p/a" --format json |jq -e '.verified==3 and .next_action=="complete" and (.can_retry|not)'
test ! -e "$dir"
echo PASS-lifecycle
