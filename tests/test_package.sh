#!/bin/bash
set -euo pipefail
pkg=$BOOMBOX_TEST_PACKAGE
root=$(cd "$(dirname "$0")/.." && pwd -P)
bash "$root/tests/check-localizations.sh" "$pkg"
cmp "$root/LICENSE" "$pkg/Resources/LICENSE"
cmp "$root/THIRD_PARTY_NOTICES.md" "$pkg/Resources/THIRD_PARTY_NOTICES.md"
work=$(mktemp -d "$root/build/tests/package.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
export HOME="$work/試験 & Home"
mkdir -p "$HOME/bin" "$work/mock"
reject() { if "$@"; then echo "Unexpected success: $1" >&2; exit 1; fi; }
for tool in swift swiftc clang xcrun codesign; do
    printf '#!/bin/bash\ntouch "$HOME/unexpected-tool"\nexit 42\n' > "$work/mock/$tool"
    chmod 755 "$work/mock/$tool"
done
export PATH="$work/mock:$PATH"
# Model the two relative symlinks used by a tap, then relocate the whole prefix.
prefix="$work/brew prefix"
rack="Cellar/boombox-tools"
version=$(jq -er .version "$pkg/manifest.json")
commit=$(jq -er .commit "$pkg/manifest.json")
keg="$prefix/$rack/$version"
mkdir -p "$prefix/bin" "$keg/bin"
cp -Rp "$pkg/." "$keg/libexec"
commands=(boombox-{tracks,export,record,import-file,import-ytdlp,info,orphans,convert,writesd,config})
entries=("$pkg"/bin/*)
[[ ${#entries[@]} == ${#commands[@]} ]] || exit 1
for name in "${commands[@]}"; do
    [[ -x "$pkg/bin/$name" ]] || exit 1
    ln -s "../libexec/bin/$name" "$keg/bin/$name"
    ln -s "../$rack/$version/bin/$name" "$prefix/bin/$name"
done
mv "$prefix" "$work/移設後"
for name in "${commands[@]}"; do
    entry="$work/移設後/bin/$name"
    [[ $("$entry" --version) == "$name $version ($commit)" ]] || exit 1
    "$entry" --help >/dev/null
done
"$work/移設後/bin/boombox-tracks" --self-test >/dev/null
(
    cd "$work"
    ffmpeg -nostdin -v error -f lavfi -i sine=duration=0.03 -c:a alac tone.m4a
    "$work/移設後/bin/boombox-convert"
    [[ -s converted/tone.mp3 && ! -e tone.mp3 && ! -e $HOME/unexpected-tool ]]
    reject env PATH=/usr/bin:/bin BOOMBOX_TOOLS_PATH=/usr/bin:/bin "$work/移設後/bin/boombox-convert" 2>err
    grep -q FFmpeg err
)
echo 'PASS ten public commands and audio conversion in relocated Homebrew layout'
for file in "$pkg"/bin/*; do "$file" --help >/dev/null; "$file" --version | grep -Fq "${file##*/} "; done
"$pkg/bin/boombox-tracks" --self-test >/dev/null &
pid=$!
"$pkg/bin/boombox-export" --self-test >/dev/null
wait "$pid"
[[ ! -e $HOME/unexpected-tool ]] || exit 1
reject env BOOMBOX_TOOLS_PATH=/usr/bin:/bin "$pkg/bin/boombox-record" --self-test 2>"$work/err"
grep -q FFmpeg "$work/err"
export PATH=${PATH#*:}
# Only the relocated test copy is modified. No Apple Events are sent.
for app in MusicTracks MusicPlaylistExporter MusicPlaylistRecorder; do
    bundle="$work/移設後/$rack/$version/libexec/Helpers/$app.app"
    script="$bundle/Contents/Resources/album_snapshot.js"
    cmp "$root/src/album_snapshot.js" "$script"
    for key in NSAppleMusicUsageDescription NSAppleEventsUsageDescription; do
        purpose=$(/usr/bin/plutil -extract "$key" raw "$bundle/Contents/Info.plist")
        [[ -n $purpose ]] || exit 1
    done
    /usr/bin/codesign --verify --strict "$bundle"
    echo '// changed' >> "$script"
    reject /usr/bin/codesign --verify --strict --verbose=3 "$bundle" >"$work/signature-error" 2>&1
    grep -Fq 'Contents/Resources/album_snapshot.js' "$work/signature-error"
done
echo 'PASS album snapshot resources, usage descriptions and signature coverage in all three helpers'
archive() {
    COPYFILE_DISABLE=1 tar -czf "$work/$1.tgz" -C "$2" Helpers Resources bin libexec manifest.json
    digest=$(shasum -a 256 < "$work/$1.tgz"); digest=${digest%% *}
}
# Exercise the bridge shipped alongside the executable without addressing Music.
/usr/bin/osascript -l JavaScript "$root/tests/test_music_bridge.js" "$pkg/Resources/music_import_bridge.js"
archive intact "$pkg"
mkdir "$work/untouched"
ln -s "$work/untouched" "$work/linked"
for target in "$work/linked" "$work/linked/" "$work/linked/."; do
    reject bash "$root/packaging/unpack.sh" "$work/intact.tgz" "$digest" "$target"
    [[ -z $(find "$work/untouched" -mindepth 1 -print -quit) ]]
done
cp -Rp "$pkg/." "$work/incomplete"
mv "$work/incomplete/Helpers/MusicPlaylistRecorder.app" "$work/removed.app"
bash "$root/packaging/inventory.sh" "$work/incomplete" > "$work/incomplete-files.json"
jq --slurpfile files "$work/incomplete-files.json" '.files=$files[0]' "$pkg/manifest.json" > "$work/incomplete/manifest.json"
reject bash "$root/packaging/verify.sh" "$work/incomplete" 2>"$work/incomplete-error"
grep -Fq public-files.txt "$work/incomplete-error"
echo 'PASS linked extraction targets and missing helper with matching inventory rejected'
cp -Rp "$pkg/." "$work/damaged"
echo changed >> "$work/damaged/Resources/music_import_bridge.js"
archive damaged "$work/damaged"
mkdir "$work/check"
reject bash "$root/packaging/unpack.sh" "$work/damaged.tgz" "$digest" "$work/check"
# The release-promotion regression runs against the canonical signed archive in test_public_archive.sh.

bundle="$work/移設後/$rack/$version/libexec/Helpers/MusicOrphans.app"
cmp "$root/src/orphan_snapshot.js" "$bundle/Contents/Resources/orphan_snapshot.js"
/usr/bin/codesign --verify --strict "$bundle"
for key in NSAppleMusicUsageDescription NSAppleEventsUsageDescription; do
    [[ -n $(plutil -extract "$key" raw "$bundle/Contents/Info.plist") ]]
done
code=0
"$work/移設後/bin/boombox-orphans" --trash "$work" </dev/null > "$work/refusal" 2>&1 || code=$?
[[ $code == 2 ]]
grep -q 'terminal' "$work/refusal"
orphans="$work/移設後/bin/boombox-orphans"
"$orphans" --help > "$work/orphan-help"
grep -q -- '--trash --batch' "$work/orphan-help"
for args in '--batch' '--batch --trash' '--trash --batch --batch' '--trash --batch'; do
    code=0
    "$orphans" $args "$work" </dev/null > "$work/refusal" 2>&1 || code=$?
    [[ $code == 2 ]]
    if [[ $args == '--trash --batch' ]]; then
        grep -q 'terminal' "$work/refusal"
    else
        grep -q 'Usage' "$work/refusal"
    fi
done
echo 'PASS relocated MusicOrphans, signed resource and refusal before non-interactive Music access'
echo 'PASS --batch requires --trash, valid syntax and interactive input'
