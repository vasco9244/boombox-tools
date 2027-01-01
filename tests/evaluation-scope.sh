#!/bin/bash
# Fresh folders only, with a synthetic Mix of three short tracks.
set -euo pipefail
umask 077
b=$1 log=$2 dest=$3
[[ $dest == /* && $log == /* && ! -e $log && ! -e $dest && -n ${BOOMBOX_FIXTURE:-} ]]
"$b" --capabilities | jq -e '.internal and .fixtures' >/dev/null
mkdir "$log" "$dest"
echo keep >"$dest/guard"
client=$(cd "$(dirname "$0")" && pwd -P)/folder-client.sh
printf '%s\n' '#!/bin/bash' 'echo late >"$out/surprise"' >"$log/late-hook"
chmod 700 "$log/late-hook"
for kind in blank late only-pdf only-hidden finder apple damaged dotted nested regenerate many large cancel eof after-replace protected;do
  export out=$dest/$kind
  mkdir "$out"
  request=1 rc=0 expect=0 answer=empty
  unset BB_AT_VALIDATE BB_TEST_POST_ERASE
  case $kind in
    blank) request=0;;
    late) request=0; export BB_AT_VALIDATE="$log/late-hook";;
    only-hidden) echo keep >"$out/.hidden";;
    finder) cat "$4" >"$out/.DS_Store";;
    apple) cat "$5" >"$out/._note";;
    dotted) echo user >"$out/._user";;
    damaged) echo broken >"$out/.DS_Store";;
    regenerate) echo old >"$out/.DS_Store";export BB_TEST_POST_ERASE=1;;
    nested) mkdir -p "$out/dir/sub/child";echo d >"$out/dir/sub/child/a";;
    many) for ((j=1;j<=1000;j++));do echo d >"$out/old$j";done;;
    large) dd if=/dev/zero of="$out/old" bs=1048576 count=64 2>/dev/null;;
    cancel|eof) echo keep >"$out/note";answer=$kind;expect=130;;
    protected) if [[ $dest == /Volumes/* ]];then echo "SKIP mode on exFAT";continue;fi
       mkdir "$out/locked";echo keep >"$out/locked/user";chmod 500 "$out/locked";expect=1;;
    *) echo PDF >"$out/keep.pdf";;
  esac
  "$b" write Mix --output "$out" --dry-run --format json >"$log/$kind.plan"
  plan=$(jq -er .plan_id "$log/$kind.plan")
  if [[ $kind == after-replace ]];then
      mv "$out" "$out.before";mkdir "$out";echo keep >"$out/note";request=0;expect=1
  fi
  bash "$client" "$b" "$answer" "$log/$kind" Mix --output "$out" --plan-id "$plan" || rc=$?
  result=$log/$kind/result
  actual=$(jq -s '[.[]|select(.type=="approval")]|length' "$log/$kind/events")
  printf '%s\t%s\t%s\n' "$kind" "$rc" "$actual"
  [[ $rc == "$expect" && $actual == "$request" && $(cat "$dest/guard") == keep ]]
  if [[ $rc == 0 ]];then
    jq -e '.verified==3 and .written==3 and .unconfirmed==0 and (has("paths_to_remove")|not)' "$result" >/dev/null
    (cd "$out";jq -r '.items[]|.sha256+"  "+.relative_path' "$result"|shasum -a 256 -c - >"$log/$kind/check")
    if [[ $kind == regenerate ]];then test "$(cat "$out/.DS_Store")" = regenerated;fi
    if [[ $request == 0 ]];then
      jq -e '.deleted==0 and .operation=="add"' "$result" >/dev/null
      if [[ $kind == late ]];then test "$(cat "$out/surprise")" = late;fi
    else
      jq -e '.deleted>0 and .operation=="empty"' "$result" >/dev/null
      test -z "$(find "$out" -name 'old*' -o -name 'dir' -o -name 'keep.pdf' -o -name '._user')"
    fi
  else
    jq -e '.deleted==0 and .written==0' "$result" >/dev/null
    if [[ $kind == protected ]];then
      chmod 700 "$out/locked"
      test "$(cat "$out/locked/user")" = keep
      jq -e '.reason=="output.erase_failed"' "$result"
    else test "$(cat "$out/note")" = keep; fi
  fi
done
