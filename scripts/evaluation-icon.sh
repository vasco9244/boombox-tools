#!/bin/bash
# Internal evaluation resource. Keep the entire square, including transparent margins.
set -euo pipefail
src=$1
out=$2
[[ $src == /* && -f $src && $out == /* && ! -e $out && ! -L $out ]]
expected=16ea7e823c162388941907cd98fccc7e40d3d9308b0707bba63235adde5cd164
[[ $(shasum -a 256 "$src" | awk '{print $1}') == "$expected" ]]
mkdir -m 700 "$out"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp "$src" "$tmp/source.png"
[[ $(shasum -a 256 "$tmp/source.png" | awk '{print $1}') == "$expected" ]]
cp "$tmp/source.png" "$out/Mark.png"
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
