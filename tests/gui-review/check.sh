#!/bin/bash
set -euo pipefail
umask 077
root=$PWD
t=$(cd "$(dirname "$0")" && pwd -P)
build=$1; work=$2
[[ $work == /* && ! -e $work && ! -L $work && $build == /* ]]
b="$build/Boombox Tools.app"
"$b/Contents/MacOS/boombox" --capabilities |jq -e '.fixtures and .internal'
export BB_TEST_SHA=$("$b/Contents/MacOS/boombox" --version|awk '{print $3}')
mkdir "$work"; cd "$work"; work=$PWD
export HOME=$work/home XDG_CONFIG_HOME=$work/config XDG_CACHE_HOME=$work/cache BOOMBOX_FIXTURE=$work/music BB_GUI_TEST=$work
unset BOOMBOX_TEST_VOLUME
mkdir home music pair out
touch .new-gui-test live sent
echo cli >probe
echo synthetic >music/library-id
for i in 1 2 3;do
 ffmpeg -v error -nostdin -f lavfi -i "sine=f=$((220*i)):d=0.4" -c:a libmp3lame -b:a 128k "music/$i.mp3"
done
jq -cn '[{kind:"playlist",id:"p",name:"Triplet",tracks:[range(1;4)|{id:tostring,title:(if .==2 then "Zulu" else "Alpha" end),file:(tostring+".mp3"),seconds:0.4}]},{kind:"playlist",id:"x",name:"Repeated",tracks:([1,2,1,3,2]|map({id:tostring,title:(if .==2 then "Zulu" else "Alpha" end),file:(tostring+".mp3"),seconds:0.4}))}]' >music/catalog.json
shasum -a 256 music/*.mp3 >sources.sha256
app="$work/Probe.app/Contents"
mkdir -p "$app/MacOS"
cp -R "$b/Contents/Resources" "$app/"
cp "$b/Contents/Info.plist" "$app/"
plutil -replace CFBundleIdentifier -string local.boombox.synthetic.review "$app/Info.plist"
cp "$b/Contents/MacOS/boombox" "$app/MacOS/fixture"
cp "$t/companion.sh" "$app/MacOS/boombox"
chmod 700 "$app/MacOS/boombox"
xcrun swiftc -swift-version 5 -module-cache-path "$root/build/evaluation-modules" -D EVALUATION_FIXTURES -target arm64-apple-macosx27.3.1 -j 6 -parse-as-library "$build/Revision.swift" "$root/gui"/*.swift "$t/review.swift" -o "$app/MacOS/BoomboxGUI"
codesign --force -s - "$app/MacOS/boombox"
codesign --force -s - "$work/Probe.app"
"$app/MacOS/BoomboxGUI" >ui.log 2>ui.err || { tail -18 ui.log; tail -8 ui.err; exit 1; }
shasum -a 256 -c sources.sha256
tail -15 ui.log

# Check the audio independently of names and of metadata returned by the CLI.
pcm() { ffmpeg -nostdin -v error -i "$1" -map 0:a -c:a pcm_s32le -f hash -hash sha256 -; }
for lang in en ja; do
    for spec in one-2:2 one-3:3 repeat-1:1 repeat-3:1 repeat-4:3 repeat-5:2; do
        dir=${spec%-*}-$lang-${spec#*-}; dir=${dir%:*}
        source=music/${spec#*:}.mp3
        path=$(find "$dir" -type f -name '*.mp3')
        [[ -f "$path" ]]
        original=$(pcm "$source")
        actual=$(pcm "$path")
        printf '%s\t%s\t%s\t%s\n' "$dir" "$source" "$original" "$actual" >>pcm.tsv
        [[ "$original" == SHA256=* && "$original" == "$actual" ]]
    done
done
[[ $(cut -f3 pcm.tsv | sort -u | wc -l) -eq 3 ]]
[[ $(grep -c '^PLAN .* true 1 1$' ui.log) -eq 4 && $(grep -c '^PLAN .* false 0 0$' ui.log) -eq 8 ]]
for lang in en ja; do
    for page in folder replace; do
        for variant in ok reverse target; do
            file=$page-plan-$variant
            test -s "$file-$lang.png"
        done
    done
    for file in history check sort warn opened reason; do test -s "$file-$lang.png"; done
done
for issue in 74 75 76; do grep "^PASS $issue " ui.log; done
for lang in en ja; do
    if cmp -s "opened-$lang.png" "reason-$lang.png"; then
        echo "Warning detail did not open ($lang)" >&2
        exit 1
    fi
done
