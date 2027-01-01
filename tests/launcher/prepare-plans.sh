#!/bin/bash
# Prepare a fresh, private GUI session from evaluation-folders.sh's synthetic inputs.
# Call after the first launch was cancelled and the app closed.
set -euo pipefail
umask 077
here=$(cd "$(dirname "$0")/.." && pwd -P)
b=$1 run=$2 inputs=$3
[[ $run == /* && $inputs == /* && $b == /* && ! -L $run && -f $run/.synthetic ]]
[[ $(cat "$run/.synthetic") =~ ^[a-f0-9]{40}$ ]]
"$b" --capabilities |jq -e --arg sha "$(cat "$run/.synthetic")" '.commit==$sha and .fixtures and .version=="1.9.1-dev"' >/dev/null
(cd "$inputs"; shasum -a 256 -c before.sha)
cd "$run"
[[ $PWD == "$(pwd -P)" && ! -L config && ! -L music && ! -L output && ! -L cache && ! -L home ]]
checkInputs(){
    [[ -d output/Large && -f output/notes/file.pdf && $(cat output/notes/file.pdf) == PDF ]] || return 1
    [[ $(find output/Large -type f | wc -l) -eq 200 && $(find output -type f | wc -l) -eq 201 ]] || return 1
    jq -r '.items[:200][] | .sha256+"  output/"+.relative_path' seed/result | shasum -a 256 -c -
}
if [[ ${4:-} == --check ]];then checkInputs; exit;fi
[[ ! -e config/boombox-tools/settings.json && -z $(ls -A output) && ! -e music/take-360.m4a ]]
shasum -a 256 -c sources.sha256
export HOME=$PWD/home XDG_CONFIG_HOME=$PWD/config XDG_CACHE_HOME=$PWD/cache BOOMBOX_FIXTURE=$PWD/music
cp "$inputs/music/"{f.flac,m.mp3,h.mp3,a.m4a,take-360.m4a} music/
mv music/catalog.json music/catalog.original
cp "$inputs/music/catalog.json" music/catalog.json
"$b" config output "$PWD/output" --format json >settings.log
"$b" config profile Player mp3 - album ascending --format json >>settings.log
bash "$here/folder-client.sh" "$b" add "$PWD/seed" Large
jq -e '.verified==203 and .new==203' seed/result
mkdir reserve
mv output/Large/20[1-3]* reserve/
mkdir output/notes
printf PDF >output/notes/file.pdf
checkInputs
find output -type f -exec shasum -a 256 {} + | LC_ALL=C sort >before.sha
"$b" write Large --dry-run --format json >before.json
jq -e '.selected==203 and .choice_required and .add.allowed and .add.new==3 and .add.existing==200 and .planned_conversions==1 and .add.conversions==1 and .empty.allowed and .empty.new==203 and .empty.conversions==1 and (.empty|has("music")|not) and (.empty|has("other")|not) and (.empty|has("reason"))' before.json
