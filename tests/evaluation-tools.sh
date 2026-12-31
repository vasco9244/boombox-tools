#!/bin/bash
# Offline Companion integration. The only tool search roots are test directories.
set -euo pipefail
umask 077
src="$1/Boombox Tools.app/Contents"
[[ $1 == /* && $2 == /* && ! -e $2 && ! -L $2 ]] || exit 2
"$src/MacOS/boombox" --capabilities | jq -e '.fixtures and .internal' >/dev/null
mkdir "$2"
root=$(cd "$2" && pwd -P)
p="$root/test prefix"
app="$root/Boombox Tools.app"
bin="$app/Contents/MacOS"
room="$p/Caskroom/boombox-tools-evaluation/1.9.1-dev.1"
mkdir -p "$room" "$bin" "$p/bin" "$root"/{home,music,config,cache,other}
cp "$src/Info.plist" "$app/Contents/"
cp -R "$src/Resources" "$app/Contents/"
cp "$src/MacOS/boombox" "$bin/"
xcrun swiftc -swift-version 5 -D EVALUATION_FIXTURES -module-cache-path "$PWD/build/evaluation-modules" \
    -parse-as-library gui/Companion.swift "$1/Revision.swift" tests/gui-tools.swift -o "$bin/BoomboxGUI"
codesign --force --sign - "$app"
ln -s "$app" "$room/Boombox Tools.app"
ln -s "$bin/boombox" "$p/bin/boombox"
xattr -w local.boombox.evaluation.prefix "$p" "$app"
cd "$root"
echo isolated >music/library-id
echo '[]' >music/catalog.json
echo '{"id":"abc","extractor_key":"Mock","formats":[{"vcodec":"none","acodec":"aac","format_id":"a","abr":128}]}' >music/video.json
for tool in ffmpeg ffprobe yt-dlp;do
    target=$(command -v "$tool")
    [[ $target == /* && -x $target ]] || exit 1
    printf '#!/bin/bash\necho "$0" >> "$HOME/calls"\nexec %q "$@"\n' "$target" >"$p/bin/$tool"
    chmod 700 "$p/bin/$tool"
    printf '#!/bin/bash\ntouch "$HOME/foreign"\nexit 90\n' >"other/$tool"
    chmod 700 "other/$tool"
done
ffmpeg -v error -nostdin -f lavfi -i 'sine=frequency=420:duration=0.4' -c:a flac test.flac
chmod 444 test.flac
probe() {
    env -i PATH="$root/other:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$root/home" BOOMBOX_FIXTURE="$root/music" \
        "$bin/BoomboxGUI" "$@"
}
probe --capabilities >tools.json
jq -e --arg b "$p/bin/" 'all(["ffmpeg","ffprobe","yt-dlp"][] as $t | (.tools[$t] and .tool_paths[$t]==($b+$t)); .)' tools.json >/dev/null
probe import "$root/test.flac" --events >import.json
jq -e '.imported==1' import.json >/dev/null
probe import https://example.invalid/demo --events --dry-run >url.json
jq -e '.planned==1' url.json >/dev/null
snapshot() { find music test.flac config cache previous -type f -exec shasum -a 256 {} + | LC_ALL=C sort; }
echo existing >previous
snapshot >initial
for tool in ffmpeg ffprobe yt-dlp;do
    grep -Fxq "$p/bin/$tool" home/calls
    mv "$p/bin/$tool" withheld
    probe --capabilities >"$tool.capabilities"
    jq -e --arg t "$tool" '.tools[$t]==false and (.tool_paths|has($t)|not)' "$tool.capabilities" >/dev/null
    input="$root/test.flac"
    if [[ $tool == yt-dlp ]];then input=https://example.invalid/demo;fi
    rc=0
    probe import "$input" --events >"$tool.json" || rc=$?
    test "$rc" -eq 1
    jq -e --arg n "$tool" '.status=="failed" and .reason=="dependency.missing" and .tool==$n' "$tool.json" >/dev/null
    snapshot >"$tool.after"
    cmp initial "$tool.after"
    mv withheld "$p/bin/$tool"
done
for link in "$p/bin/boombox" "$room/Boombox Tools.app";do
    mv "$link" detached
    probe --capabilities | jq -e '.tool_paths=={}' >/dev/null
    mv detached "$link"
done
xattr -w local.boombox.evaluation.prefix "$p:$root/other" "$app"
probe --capabilities | jq -e '.tool_paths=={}' >/dev/null
test ! -e home/foreign
echo "PASS installed prefix, competing PATH, offline tool calls, missing tools, retained files, broken bindings"
