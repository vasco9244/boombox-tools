#!/bin/bash
# Process probe for an isolated TEST BUNDLE only. Never use real media.
set -euo pipefail
p=$BB_GUI_TEST
[[ "$p" == /* && "$BOOMBOX_FIXTURE" == "$p/music" && -f "$p/.new-gui-test" ]]
kind=$(cat "$p/probe")
printf '%s\t%s\n' "$kind" "$*" >>"$p/spawns.tsv"
if [[ $kind == cli ]];then
  [[ " $* " != *" --volume "* ]]
  exec "$(dirname "$0")/fixture" "$@"
fi
id=$(uuidgen)
base="{\"protocol_version\":\"1.9\",\"version\":\"1.9.0-dev\",\"commit\":\"$BB_TEST_SHA\",\"command\":\"$1\",\"run_id\":\"$id\""
echo "$base,\"type\":\"start\",\"sequence\":1}"
if [[ $kind == warning* ]]; then
  rows='[{"ordinal":2,"id":"q","title":"Zulu","action":"export"},{"ordinal":4,"id":"other","title":"Alpha","action":"export"},{"ordinal":5,"id":"q","title":"Zulu","action":"export"}]'
  code=artwork.unavailable; status=ok; rc=0
  [[ $kind != warning-unknown ]] || code=future.sample
  if [[ $kind == warning-partial ]]; then status=partial; rc=1; rows=$(echo "$rows"|jq -c '.[1].action="failed"'); fi
  echo "$base,\"type\":\"warning\",\"sequence\":2,\"id\":\"q\",\"ordinal\":5,\"code\":\"$code\",\"message\":\"Cover service unavailable\",\"reason\":\"cover.offline\"}"
  echo "$base,\"type\":\"result\",\"sequence\":3,\"status\":\"$status\",\"items\":$rows,\"selected\":3,\"selection_id\":\"synthetic\"}"
  exit "$rc"
fi
[[ "$1" == write && $kind == plan-* ]]
gate=folder; mode=folder; dry=false
while (($#));do
 case $1 in
  --volume) gate=erase; mode=replace; dest="/Volumes/$2"; label=$2; shift;;
  --output) dest=$2; shift;;
  --dry-run) dry=true;;
 esac
 shift
done
if $dry; then
  case $kind in
   plan-reverse) if [[ $mode == folder ]];then mode=replace;else mode=folder;fi;;
   plan-target) if [[ $gate == erase ]];then label=Other;else dest="$dest-other";fi;;
   plan-path) dest="$dest-other";;
  esac
fi
plan=$(jq -nc --arg mode "$mode" --arg dest "$dest" --arg label "${label:-}" '
 {mode:$mode,destination:$dest,profile:"Test",selected:1,required_bytes:8192,
 items:[{ordinal:2,id:"two",title:"Preview",operation:"copy",state:"saved_verified"}]} +
 if $label=="" then {} else {erase:[],volume:{volume:$label,capacity:12345678,uuid:"4FE414A5-4F4A-4853-A1A6-F98802179F00"}} end')
if $dry; then
 echo "$base,\"type\":\"result\",\"sequence\":2,\"status\":\"ok\",${plan#\{}"
else
 echo "$kind" >>"$p/live"
 nonce=$(uuidgen)
 echo "$base,\"type\":\"approval\",\"sequence\":2,\"request_id\":\"$nonce\",\"kind\":\"$gate\",\"plan\":$plan}"
 IFS= read -r line || exit 130
 echo "$kind" >>"$p/sent"
 echo "$line" | jq -e --arg id "$id" --arg nonce "$nonce" --arg gate "$gate" '.run_id==$id and .request_id==$nonce and .kind==$gate and .answer==(if $gate=="erase" then "TestCard" else "yes" end)' >/dev/null
 echo "$base,\"type\":\"result\",\"sequence\":3,\"status\":\"ok\",\"verified\":1,\"media_state\":\"verified\",${plan#\{}"
fi
