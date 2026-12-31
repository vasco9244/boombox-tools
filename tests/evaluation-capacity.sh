#!/bin/bash
# Use a new output directory on the target volume and a seeded synthetic Mix.
set -euo pipefail
b=$1 log=$2 out=$3 unit=$4
[[ $b == /* && $out == /* && $log == /* && ! -e $out && ! -L $out && -n ${BOOMBOX_FIXTURE:-} ]]
"$b" --capabilities | jq -e '.internal and .fixtures'
mkdir "$log" "$out"
echo keep >"$out/old.pdf"
shasum -a 256 "$out/old.pdf" >"$log/prior"
run(){ bash "$(dirname "$0")/folder-client.sh" "$b" "$2" "$log/$1" Mix --output "$out"; }
rc=0; BB_TEST_UNKNOWN_ALLOCATION=1 run unknown empty || rc=$?
[[ $rc == 1 ]]
jq -e '.reason=="capacity.unknown" and (.deleted//0)==0 and (.written//0)==0' "$log/unknown/result"
shasum -a 256 -c "$log/prior"
run first empty
run reuse add
jq -e '.verified==3 and .written==0 and .required_bytes==0 and .allocated_audio_bytes==0' "$log/reuse/result"
run replace empty
for kind in first replace;do
    n=0
    jq -r '.items[].relative_path' "$log/$kind/result" >"$log/$kind/paths"
    while IFS= read -r path;do
        size=$(stat -f %z "$out/$path")
        blocks=$(stat -f %b "$out/$path")
        alloc=$(( (size+unit-1)/unit*unit ))
        echo "$path $size $alloc $blocks" >>"$log/$kind/stat"
        [[ $alloc == $((blocks*512)) ]]
        n=$((n+alloc))
    done <"$log/$kind/paths"
    jq -e --argjson n "$n" --argjson u "$unit" '.verified==3 and .written==3 and .allocation_unit==$u and .allocated_audio_bytes==$n and .required_bytes>$n' "$log/$kind/result"
done
