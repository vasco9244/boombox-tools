#!/bin/bash
# Local evaluation only. No upload, installation or change to the input app.
set -euo pipefail
umask 077
fail() { echo "ERROR $*" >&2; exit 1; }
[[ $# == 4 ]] || fail "Usage: $0 package|diagnostic APP NEW_DIR REVISION, or sign APP NEW_DIR IDENTITY_SHA1"
mode=$1 app=$2 out=$3 arg=$4
[[ $app == /*/"Boombox Tools.app" && -d $app && ! -L $app && $out == /* && ! -e $out && ! -L $out ]] || fail "Use an existing app and a new absolute output directory."
app=$(cd "$app" && pwd -P)
out=$(cd "$(dirname "$out")" && pwd -P)/$(basename "$out")
[[ ! -e $out && ! -L $out ]] || fail "Output already exists."
case "$out/" in "$app/"*) fail "Choose a separate output tree.";; esac
case $mode in
  package|diagnostic) [[ $arg =~ ^[1-9][0-9]*$ ]] || fail "Expected a positive Cask revision.";;
  sign) [[ $arg =~ ^[A-Fa-f0-9]{40}$ ]] || fail "Expected a Developer ID Application identity fingerprint.";;
  *) fail "Unknown operation.";;
esac
info="$app/Contents/Info.plist"
plist() { /usr/bin/plutil -extract "$1" raw -o - "$info"; }
id=$(plist CFBundleIdentifier)
case $id in
  local.boombox.evaluation.gui|local.boombox.evaluation.gui.synthetic) ;;
  *) fail "Unexpected bundle identifier.";;
esac
[[ $(plist CFBundleExecutable) == BoomboxGUI && $(plist CFBundleShortVersionString) == 1.9.1 &&
   $(plist LSMinimumSystemVersion) == 27.3.1 && $(plist CFBundleIconFile) == AppIcon ]] || fail "Unexpected application metadata."
for f in AppIcon.icns Mark.png Locales/en.json Locales/ja.json;do
    [[ -s "$app/Contents/Resources/$f" ]] || fail "Missing $f"
done
[[ -z $(find "$app" -type l -print -quit) ]] || fail "Unexpected symlink."
# Do not let launchers, synthetic inputs or unrelated resources enter either ZIP.
(cd "$app/Contents"
   actual=$(find . -type f | LC_ALL=C sort)
   expected=$(printf '%s\n' ./Info.plist ./MacOS/{BoomboxGUI,boombox} \
       ./Resources/{AppIcon.icns,Locales/en.json,Locales/ja.json,Mark.png,album_snapshot.js,music_import_bridge.js,orphan_snapshot.js} \
       ./_CodeSignature/CodeResources | LC_ALL=C sort)
   [[ $actual == "$expected" ]]
) || fail "Unexpected bundle contents."
[[ $(shasum -a 256 "$app/Contents/Resources/Mark.png" | cut -d' ' -f1) == 16ea7e823c162388941907cd98fccc7e40d3d9308b0707bba63235adde5cd164 ]] || fail "Unexpected product mark."
for name in boombox BoomboxGUI;do
    path="$app/Contents/MacOS/$name"
    [[ -x $path && $(lipo -archs "$path") == arm64 ]] || fail "Expected arm64 $name."
    xcrun vtool -show-build "$path" | grep -Eq '^[[:space:]]*minos 27\.3\.1$' || fail "Unexpected minimum system for $name."
    codesign --verify --strict "$path"
done
codesign --verify --deep --strict "$app"
if [[ $mode == sign ]]; then
    # Explicit, separately authorized signing only. Timestamping contacts Apple.
    security find-identity -v -p codesigning | grep -iE " $arg \"Developer ID Application:" >/dev/null ||
        fail "Developer ID Application identity unavailable."
    mkdir "$out"
    copy="$out/Boombox Tools.app"
    ditto "$app" "$copy"
    flags=(--force --sign "$arg" --options runtime --timestamp)
    entitlement=()
    if [[ $id == local.boombox.evaluation.gui ]]; then
        entitlement=(--entitlements "$(dirname "$0")/../packaging/evaluation-cli.entitlements")
    fi
    codesign "${flags[@]}" ${entitlement[@]+"${entitlement[@]}"} "$copy/Contents/MacOS/boombox"
    codesign "${flags[@]}" "$copy"
    codesign --verify --deep --strict "$copy"
    ditto -c -k --keepParent "$copy" "$out/for-notarization.zip"
    echo "Signed copy only. Not submitted or stapled."
    exit
fi
if [[ $mode == package ]];then
    for code in "$app" "$app/Contents/MacOS/boombox"; do
        codesign --verify --strict -R='anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$code" ||
            fail "Developer ID Application signature required."
    done
    xcrun stapler validate "$app"
    spctl --assess --type execute -vv "$app"
else
    echo "DIAGNOSTIC ONLY. Signing, policy and installed launch are not certified." >&2
fi
mkdir "$out"
out=$(cd "$out" && pwd -P)
mkdir "$out/Casks"
zip="boombox-tools-evaluation-1.9.1-dev.$arg.zip"
ditto -c -k --keepParent "$app" "$out/$zip"
url=$(jq -rn --arg f "$out/$zip" '$f | split("/") | map(@uri) | join("/")')
sha=$(shasum -a 256 "$out/$zip" | cut -d' ' -f1)
cask=Casks/boombox-tools-evaluation.rb
cat > "$out/$cask" <<HEAD
cask "boombox-tools-evaluation" do
  version "1.9.1-dev.$arg"
  sha256 "$sha"
  url "file://$url"
HEAD
cat >> "$out/$cask" <<'RUBY'
  name "Boombox Tools"
  desc "Local evaluation only"
  homepage "https://github.com/vasco9244/boombox-tools"

  depends_on arch: :arm64
  depends_on macos: :golden_gate
  depends_on formula: "ffmpeg"
  depends_on formula: "yt-dlp"

  preflight_steps do
    run "/bin/bash", args: ["-c", 'IFS=. read -r a b c <<< "$(/usr/bin/sw_vers -productVersion)"; (( a > 27 || a == 27 && (b > 3 || b == 3 && c >= 1) )) || { echo "Requires macOS 27.3.1 or newer" >&2; exit 1; }']
  end

  app "Boombox Tools.app"
  binary "#{appdir}/Boombox Tools.app/Contents/MacOS/boombox"
  installed_app = "#{appdir}/Boombox Tools.app"
  postflight_steps do
    run "/usr/bin/xattr", args: ["-w", "local.boombox.evaluation.prefix", "#{HOMEBREW_PREFIX}", installed_app]
  end
end
RUBY
(cd "$out"; shasum -a 256 "$zip" "$cask" > SHA256SUMS)
