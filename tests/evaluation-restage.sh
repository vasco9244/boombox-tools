#!/bin/bash
# Fresh isolated Record catalog (two synthetic takes) with an MP3-only profile.
set -euo pipefail
umask 077
b=$1 p=$2 dest=$3
[[ -n $BOOMBOX_FIXTURE && $p == /* && $dest == /* && ! -e $dest ]]
"$b" --capabilities | jq -e '.fixtures and .internal'
mkdir "$p" "$dest"
client=$(dirname "$0")/folder-client.sh
db=$XDG_CACHE_HOME/boombox-tools/cache.sqlite3
rec=$XDG_CACHE_HOME/boombox-tools/recordings
rows(){ sqlite3 -readonly "$db" 'select file,hash,inode from takes where verified=1 order by id'; }
stage(){
    bash "$client" "$b" yes "$p/$1" Record --stage
    result=$p/$1/result
    id=$(jq -er .prepared_id "$result")
    work=$("$b" config show --format json | jq -er .work)/$(jq -er .run_id "$result")
    [[ $work == "$XDG_CACHE_HOME"/boombox-tools/work/* && -d $work ]]
    jq -se --argjson n "$2" '([.[]|select(.type=="recorded")]|length)==$n and
        ([.[]|select(.type=="approval")|.kind]==(if $n>0 then ["record"] else [] end)) and
        .[-1].converted==12' "$p/$1/events"
}
finish(){
    local out="$dest/$1"
    mkdir "$out"
    bash "$client" "$b" add "$p/$1" --prepared "$id" --output "$out"
    jq -e '.verified==12 and .written==12 and .converted==0 and .new_recording_count==0' "$p/$1/result"
    (cd "$out";jq -r '.items[]|.sha256+"  "+.relative_path' "$p/$1/result"|shasum -a256 -c -)
}
"$b" write Record --stage --dry-run --format json |jq -e '.new_recording_count==2 and .recording_duration_seconds==540'
stage first 2
rows >"$p/before"
old=$id
echo keep >"$dest/pdf"
mv "$work/output-3.mp3" "$p/held"
rc=0; bash "$client" "$b" empty "$p/expired" --prepared "$id" --output "$dest" || rc=$?
[[ $rc == 1 && $(cat "$dest/pdf") == keep ]]
jq -e '.reason=="preparation.changed" and .next_action=="prepare" and .deleted==0 and .written==0' "$p/expired/result"
stage again 0
[[ $id != "$old" ]]
mv "$work/output-2.mp3" "$p/saved"
cp "$p/saved" "$work/output-2.mp3"
chmod 000 "$work/output-2.mp3"
rc=0; bash "$client" "$b" empty "$p/blocked" --prepared "$id" --output "$dest" || rc=$?
[[ $rc == 1 && $(cat "$dest/pdf") == keep ]]
jq -e '.next_action=="recheck" and .deleted==0 and .written==0' "$p/blocked/result"
chmod 600 "$work/output-2.mp3"
finish reused
cmp "$work/output-2.mp3" "$p/saved"
rows | cmp - "$p/before"
bad=$(cut -d'|' -f1 "$p/before"|head -1)
printf damaged >>"$rec/$bad"
shasum -a256 "$rec/$bad" >"$p/hold.sha"
"$b" write Record --stage --dry-run --format json >"$p/plan"
jq -e '.new_recording_count==1 and .reuse_count==1 and (.recording_duration_seconds==180 or .recording_duration_seconds==360)' "$p/plan"
rc=0; bash "$client" "$b" cancel "$p/declined" Record --stage || rc=$?
[[ $rc == 130 ]]
jq -se '([.[]|select(.type=="approval")|.kind]==["record"]) and all(.type!="recorded")' "$p/declined/events"
rows |cmp - "$p/before"
shasum -a256 -c "$p/hold.sha"
stage single 1
finish replaced
rows >"$p/after"
[[ $(wc -l <"$p/after") == 2 ]]
tail -1 "$p/before" |cmp - <(tail -1 "$p/after")
shasum -a256 -c "$p/hold.sha"
(cd "$rec";awk -F'|' '{print $2"  "$1}' "$p/after"|shasum -a256 -c -)
[[ $(sqlite3 -readonly "$db" 'pragma integrity_check') == ok ]]
