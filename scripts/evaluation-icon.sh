#!/bin/bash
# Internal evaluation resource. Only the left artwork belongs to this app.
set -euo pipefail
src=$1
out=$2
[[ $src == /* && -f $src && $out == /* && ! -e $out && ! -L $out ]]
expected=808d1cdbb43bdef4786ed29ac62c495ab44f85a9b30b09238689ec0fdf865c79
[[ $(shasum -a 256 "$src" | awk '{print $1}') == "$expected" ]]
mkdir -m 700 "$out"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp "$src" "$tmp/source.png"
[[ $(shasum -a 256 "$tmp/source.png" | awk '{print $1}') == "$expected" ]]
sips --cropToHeightWidth 800 800 --cropOffset 43 94 "$tmp/source.png" --out "$out/Mark.png" >/dev/null
mkdir "$tmp/AppIcon.iconset"
for n in 16 32 128 256 512; do
    for x in 1 2; do
        suffix=''
        if [[ $x == 2 ]]; then suffix=@2x; fi
        sips --resampleWidth $((n*x)) "$out/Mark.png" --out "$tmp/AppIcon.iconset/icon_${n}x${n}$suffix.png" >/dev/null
    done
done
iconutil -c icns "$tmp/AppIcon.iconset" -o "$out/AppIcon.icns"
iconutil -c iconset "$out/AppIcon.icns" -o "$tmp/check.iconset"
[[ -s $tmp/check.iconset/icon_512x512@2x.png ]]
shasum -a 256 "$out/Mark.png" "$out/AppIcon.icns"
