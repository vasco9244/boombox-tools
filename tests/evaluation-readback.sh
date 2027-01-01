#!/bin/bash
# Synthetic Record playlist (12 rows, 2 cached takes). Alter only this test's own output.
set -euo pipefail
umask 077
b=$1 root=$2
[[ $b == /* && $root == /* && -n ${BOOMBOX_FIXTURE:-} && ! -e $root ]]
"$b" --capabilities | jq -e '.internal and .fixtures' >/dev/null
mkdir "$root"
client=$(cd "$(dirname "$0")" && pwd)/folder-client.sh
mkdir "$root/control"
bash "$client" "$b" yes "$root/setup" Record --output "$root/control"
jq -e '.verified==12 and .unconfirmed==0' "$root/setup/result"
fail=0
for kind in empty pdf multiple lost retained; do
    d="$root/$kind"; out="$d/out"
    mkdir "$d" "$out"
    if [[ $kind == retained ]];then
        bash "$client" "$b" add "$d/seed" Record --output "$out"
    elif [[ $kind == pdf ]];then echo pdf > "$out/old.pdf";fi
    "$b" write Record --output "$out" --dry-run --format json >"$d/plan"
    relativePath(){ jq -r --argjson i "$1" '.items[$i].relative_path' "$d/plan"; }
    first="$out/$(relativePath 0)"; second="$out/$(relativePath 1)"
    [[ $first == "$out/Record/001 One.mp3" && $second == "$out/Record/002 Two.mp3" ]]
    action=empty; [[ $kind != retained ]] || action=add
    mkfifo "$d/in" "$d/events.pipe"
    BB_TEST_READBACK_SYNC=1 "$b" write Record --output "$out" --plan-id "$(jq -r .plan_id "$d/plan")" --events --approval-events <"$d/in" >"$d/events.pipe" &
    pid=$!
    exec 3>"$d/in"
    while IFS= read -r line;do
        printf '%s\n' "$line" >>"$d/events"
        case "$line" in
          *'"type":"approval"'*) jq -c --arg a "$action" '{run_id,request_id,kind,answer:$a}' <<<"$line" >&3;;
          *'"type":"before_readback"'*)
            for file in "$first" "$second";do
                [[ $file == "$first" || $kind == multiple ]] || break
                if [[ $kind == lost ]];then mv "$file" "$d/removed";else
                    count=$(stat -f %z "$file")
                    printf 'CHANGED!' | dd of="$file" bs=1 seek=$((count-1024)) conv=notrunc 2>/dev/null
                    [[ $(stat -f %z "$file") == "$count" ]]
                fi
            done
            jq -er .run_id <<<"$line" >&3;;
        esac
    done <"$d/events.pipe"
    exec 3>&-
    rc=0; wait "$pid" || rc=$?
    unlink "$d/events.pipe";unlink "$d/in"
    echo "$rc" >"$d/exit"
    tail -1 "$d/events" >"$d/result"
    "$b" config jobs --format json >"$d/jobs"
    n=11; [[ $kind != multiple ]] || n=10
    w=12; [[ $kind != retained ]] || w=0
    jq -r '.items[]|.sha256+"  "+.relative_path' "$d/result" >"$d/check"
    (cd "$out"; shasum -a 256 -c "$d/check" >"$d/read" 2>&1 || :)
    [[ $(grep -c ': OK$' "$d/read") == "$n" && $rc == 1 ]]
    jq -c '{status,reason,deleted,written,verified,unconfirmed}' "$d/result"
    jq -e --argjson w "$w" --argjson n "$n" --slurpfile j "$d/jobs" '
      .type=="result" and .status=="partial" and .reason=="output.unconfirmed" and .written==$w and
      .verified==$n and .unconfirmed==12-$n and
      ([.items[].state][:12-$n]|all(.=="unconfirmed")) and
      ([.items[].state][12-$n:]|all(.=="saved_verified" or .=="existing_verified")) and
      (.run_id as $id|any($j[0].jobs[];.job_id==$id and .confirmed==$n and .unconfirmed==12-$n and (.unconfirmed_paths|length)==12-$n and (.finished|not)))' "$d/result" || fail=1
    if [[ $kind == empty ]];then
        "$b" write Record --output "$out" --dry-run --format json >"$d/retry"
        jq -e '.add.existing==11 and .add.reason=="output.conflict"' "$d/retry"
    fi
done
exit "$fail"
