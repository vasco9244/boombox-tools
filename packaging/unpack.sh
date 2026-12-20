#!/bin/bash
# Only unpack an explicitly identified local artifact into a new empty directory.
set -euo pipefail
export LC_ALL=C
archive=$(/bin/realpath "$1")
digest=$2
target=$3
# A trailing slash or "/." would force -L to inspect the link's destination.
while [[ $target == */ || $target == */. ]]; do
    target=${target%/}
    target=${target%/.}
done
[[ $digest =~ ^[0-9a-f]{64}$ && -d $target && ! -L $target ]] || exit 1
first=$(cd "$target" && find . -mindepth 1 -print -quit)
[[ -z $first ]] || exit 1
scratch=$(mktemp -d "${target%/*}/.archive.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cp "$archive" "$scratch/package.tgz"
hash=$(shasum -a 256 < "$scratch/package.tgz")
[[ ${hash%% *} == "$digest" ]] || { echo 'ERROR パッケージのSHA-256が一致しません' >&2; exit 1; }
tar -tzf "$scratch/package.tgz" > "$scratch/list"
while IFS= read -r member; do
    [[ $member =~ ^[a-zA-Z0-9_./-]+$ && $member != /* && /$member/ != */../* && /$member/ != */./* ]] || exit 1
done < "$scratch/list"
awk 'seen[$0]++ {bad=1} END {exit bad}' "$scratch/list"
tar -tvzf "$scratch/package.tgz" > "$scratch/details"
bytes=$(awk 'substr($1,1,1)!~/^[-d]$/ || $5 !~ /^[0-9]+$/ {bad=1} {sum+=$5} END {if (bad) exit 1; printf "%.0f",sum}' "$scratch/details")
free_kb=$(df -Pk "$target" | awk 'NR==2 {print $4}')
[[ $free_kb =~ ^[0-9]+$ && $free_kb -gt $(( (bytes+1023)/1024 )) ]] || { echo 'ERROR 展開に必要な空き容量を確認できません' >&2; exit 1; }
tar -xzpf "$scratch/package.tgz" --no-same-owner -C "$target"
bash "$(dirname "$0")/verify.sh" "$target"
