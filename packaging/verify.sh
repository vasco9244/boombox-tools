#!/bin/bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
cd "${1:?package directory}"
[[ $(uname -m) == arm64 && $(sw_vers -productVersion | cut -d. -f1) -ge 27 ]] || exit 1
[[ -f manifest.json && ! -L manifest.json && -z $(find . ! -type f ! -type d -print -quit) ]] || exit 1
for notice in LICENSE THIRD_PARTY_NOTICES.md; do
    cmp -s "$here/../$notice" "Resources/$notice" || { echo "ERROR 同梱文書が原本と一致しません $notice" >&2; exit 1; }
done
/usr/bin/jq -e '.product=="boombox-tools" and .architecture=="arm64" and .minos=="27.0" and (.version|test("^[0-9]+\\.[0-9]+\\.[0-9]+(-[A-Za-z0-9.-]+)?$")) and (.commit|test("^[0-9a-f]{40}$")) and (.dirty|type=="boolean")' manifest.json >/dev/null
expected=$(/usr/bin/jq -cS '.files' manifest.json)
actual=$(bash "$here/inventory.sh" "$PWD" | /usr/bin/jq -cS .)
[[ -n $expected && $expected == "$actual" ]] || { echo 'ERROR manifestの内容が一致しません' >&2; exit 1; }
# A missing helper can agree with a manifest generated from the same incomplete build.
/usr/bin/jq -r '.files[].path' manifest.json | cmp -s - "$here/public-files.txt" || {
    echo 'ERROR パッケージの収録ファイルが public-files.txt と一致しません' >&2
    exit 1
}
for app in Helpers/*.app; do /usr/bin/codesign --verify --strict "$app"; done
for file in Helpers/*.app/Contents/MacOS/* libexec/boombox-import-{file,ytdlp} libexec/native-io libexec/boombox-config; do
    [[ -x $file ]] || exit 1
    /usr/bin/codesign --verify --strict "$file"
    sig=$(/usr/bin/codesign -dvv "$file" 2>&1)
    [[ $sig == *"Signature=adhoc"* ]] || exit 1
    [[ $(/usr/bin/file -b "$file") == "Mach-O 64-bit executable arm64"* ]] || exit 1
    if [[ ${2:-} == --build-audit ]]; then
        xcrun vtool -show-build "$file" | awk '$1=="minos" {ok=($2=="27.0")} END {exit !ok}'
        otool -L "$file" | awk 'NR>1 && $1 !~ /^\/(usr\/lib|System\/Library)\// {bad=1} END {exit bad}'
        otool -l "$file" | awk '/cmd LC_RPATH/ {getline;getline;if ($2 !~ /^\/usr\/lib\/swift/) bad=1} END {exit bad}'
    fi
done
for app in Helpers/*.app; do [[ $(plutil -extract LSMinimumSystemVersion raw "$app/Contents/Info.plist") == 27.0 ]]; done
entries=(bin/*)
[[ ${#entries[@]} == 10 ]] || exit 1
for name in boombox-{export,record,tracks,info,orphans,import-file,import-ytdlp,convert,writesd,config}; do
    [[ -x bin/$name ]] || exit 1
done
for name in boombox-{info,import-file,import-ytdlp,convert,writesd,config}; do
    [[ -x libexec/$name ]] || exit 1
done
