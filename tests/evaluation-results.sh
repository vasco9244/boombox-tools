#!/bin/bash
# Run with a fresh synthetic Mix (3 positions), MP3 profile and an unused root.
set -euo pipefail
b=$1 d=$2 mode=${3:-fixed}
test -n "${BOOMBOX_FIXTURE:-}"
[[ $d = /* && ! -e $d && ! -L $d ]]
client=$(cd "$(dirname "$0")" && pwd -P)/folder-client.sh
mkdir "$d"
for k in low alias unknown interrupt two conflict control writing checking;do
  if [[ $mode == before && ( $k == writing || $k == checking ) ]]; then continue; fi
  p=$d/$k
  mkdir -p "$p/out" "$p/other"
  bash "$client" "$b" add "$p/base" Mix --output "$p/out"
  echo keep >"$p/other/guard"
  out=$p/out
  fault=BB_TEST_AFTER_FREE=1 del=4 w=0 v=0 rc=0
  case $k in
    alias) out="$p/./out/";;
    unknown) fault=BB_TEST_AFTER_FREE=unknown;;
    interrupt) fault=BB_TEST_INTERRUPT_ERASE=1;del=1;;
    two) mv "$out"/Mix/003* "$p/";del=3;;
    conflict) echo changed >>"$out"/Mix/001*;;
    control) fault=BB_NO_FAULT=1; w=3;v=3;;
    writing) fault=BB_TEST_STOP_WRITE=1; w=1;;
    checking) fault=BB_TEST_STOP_VERIFY=1; w=3;v=1;;
  esac
  "$b" write Mix --stage --format json >"$p/ready"
  id=$(jq -er .prepared_id "$p/ready")
  "$b" write --prepared "$id" --output "$out" --dry-run --format json >"$p/plan"
  jq -e 'any(.items[];.state=="existing")' "$p/plan" >/dev/null
  env "$fault" bash "$client" "$b" empty "$p/attempt" --prepared "$id" --output "$out" || rc=$?
  f=$p/attempt/result
  jq -c --arg k "$k" '[$k,.status,.reason,.deleted,.written,.verified,.unconfirmed,[.items[].state]]' "$f"
  [[ $rc == 1 || ( $rc == 0 && $k == control ) ]]
  jq -e --argjson d "$del" --argjson w "$w" --argjson v "$v" '.deleted==$d and .written==$w and .verified==$v and .unconfirmed==3-$v' "$f" >/dev/null
  [[ $k == interrupt || $(find "$out" -type f|wc -l) == "$w" ]] || test "$(find "$out" -type f|wc -l)" -eq "$w"
  if [[ $mode == before && $k != control ]];then
     jq -e 'any(.items[];.state=="existing" or .state=="conflict")' "$f" >/dev/null
  else
     jq -e 'all(.items[]; (.state=="saved_verified" or .state=="unconfirmed") and (has("conflict")|not)) and ([.items[]|select(.state=="saved_verified")]|length)==.verified' "$f" >/dev/null
  fi
  if [[ $mode == fixed ]];then
    "$b" config jobs --format json >"$p/jobs"
    jq -e --slurpfile j "$p/jobs" '
      . as $r | any($j[0].jobs[];
        .job_id==$r.run_id and .deleted==$r.deleted and .confirmed==$r.verified and
        .unconfirmed==$r.unconfirmed and .written==$r.written and
        [.items[].state]==[$r.items[].state] and
        ([.items[]|select(.written)]|length)==$r.written and
        ([.items[]|select(.verified)]|length)==$r.verified)' "$f" >/dev/null
  fi
  [[ $k != control ]] || continue
  "$b" config output "$p/other" --format json >"$p/config"
  bash "$client" "$b" add "$p/retry" --prepared "$id"
  jq -se --arg id "$id" '([.[]|select(.type=="approval")]|length)==1 and (.[-1]|.prepared_id==$id and .verified==3 and .converted==0)' "$p/retry/events"
  (cd "$p/other"; jq -r '.items[]|.sha256+"  "+.relative_path' "$p/retry/result"|shasum -a256 -c - >"$p/check")
  [[ $(cat "$p/other/guard") == keep ]]
done
