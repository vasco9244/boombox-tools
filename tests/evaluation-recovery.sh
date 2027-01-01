#!/bin/bash
# Fresh Mix playlist with three positions and MP3 profile.
set -euo pipefail
umask 077
b=$1 root=$2
[[ $root == /* && -n $BOOMBOX_FIXTURE && ! -e $root ]]
"$b" --capabilities | jq -e '.internal and .fixtures' >/dev/null
mkdir "$root"
client=$(dirname "$0")/folder-client.sh
cat >"$root/change" <<'END'
#!/bin/bash
set -eu
case $fault in
  equal) mv "$file" "$d/original"; cp "$d/original" "$file";;
  missing) mv "$file" "$d/original";;
  link) mv "$file" "$d/original";ln -s "$d/original" "$file";;
  denied) chmod 000 "$file";;
  corrupt) touch -r "$file" "$d/stamp"; printf BAD | dd of="$file" conv=notrunc 2>/dev/null; touch -r "$d/stamp" "$file";;
esac
END
chmod 700 "$root/change"
check(){ "$b" write --prepared "$id" --stage --dry-run --format json; }
export d file fault
for fault in equal missing link corrupt denied;do
  for when in before add empty;do
    d=$root/$fault-$when
    mkdir "$d" "$d/out"
    echo protected >"$d/out/keep.pdf"
    "$b" write Mix --stage --format json >"$d/ready"
    id=$(jq -er .prepared_id "$d/ready")
    file=$(jq -er '.work+"/"+.run_id+"/output-1.mp3"' "$d/ready")
    shasum -a256 "$file" >"$d/hash"
    hook="$root/change"; action=$when
    if [[ $when == before ]];then
      "$hook"; hook=; action=add
      check >"$d/check" || :
    fi
    rc=0
    BB_BEFORE_REPLY=$hook bash "$client" "$b" "$action" "$d/run" --prepared "$id" --output "$d/out" || rc=$?
    [[ $fault != denied ]] || chmod 600 "$file"
    result=$d/run/result
    q=0; check >"$d/after" || q=$?
    jq -cr --arg n "$fault-$when" --slurpfile p "$d/after" '[$n,.status,.reason,.preparation_state,.next_action,.deleted,.written,.verified,.cleanup_pending,$p[0].next_action]' "$result"
    [[ $when == before ]] || jq -se '[.[]|select(.kind=="choice" and .type=="approval")]|length==1' "$d/run/events" >/dev/null
    if [[ $fault == equal ]];then
      [[ $rc == 0 && $q == 1 && -f $d/original ]]
      cmp "$d/original" "$file"
      jq -e '.verified==3 and .converted==0 and .new_recording_count==0 and .cleanup_pending==1 and .next_action=="complete"' "$result" >/dev/null
      (cd "$d/out";jq -r '.items[]|.sha256+"  "+.relative_path' "$result"|shasum -a256 -c - >"$d/verified")
      continue
    fi
    [[ $rc == 1 && $(cat "$d/out/keep.pdf") == protected && $(ls -A "$d/out") == keep.pdf ]]
    jq -e '.written==0 and .deleted==0 and .verified==0 and .unconfirmed==3' "$result" >/dev/null
    if [[ $fault == denied ]];then
      jq -e '.reason=="preparation.unavailable" and .next_action=="recheck"' "$result" >/dev/null
      [[ $q == 0 ]]
      jq -e --arg id "$id" '.prepared_id==$id and .can_retry and .converted==0' "$d/after" >/dev/null
      shasum -a256 -c "$d/hash" >/dev/null
      bash "$client" "$b" add "$d/retry" --prepared "$id" --output "$d/out"
      jq -e '.verified==3 and .converted==0' "$d/retry/result" >/dev/null
    else
      [[ $q == 1 ]]
      jq -se 'all(.reason=="preparation.changed" and .next_action=="prepare" and .preparation_state=="inactive" and .can_retry==false)' "$result" "$d/after" >/dev/null
      if [[ -f $d/original ]];then
        [[ ! -L $file ]] || unlink "$file"
        mv "$d/original" "$file"
        if check >"$d/restored";then exit 1;fi
      fi
    fi
  done
done
