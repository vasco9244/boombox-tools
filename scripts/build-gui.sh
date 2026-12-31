#!/bin/bash
# Internal evaluation only. Never search PATH for a companion CLI.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
out=$1
source_png=$2
[[ $out == /* && ! -e $out && ! -L $out ]]
mode=()
suffix=""
extra=()
case ${3:-} in
  --fixtures) mode=(-D EVALUATION_FIXTURES); suffix=.synthetic; extra=(tests/gui-drive.swift);;
  "") ;;
  *) exit 2;;
esac
mkdir -m 700 "$out"
bash scripts/evaluation-icon.sh "$source_png" "$out/art"
bash scripts/build-evaluation.sh "$out/tools" "${@:3}"
commit=$(git rev-parse HEAD)
if [[ -n $(git status --porcelain --untracked-files=normal) ]]; then commit=$commit-dirty; fi
[[ $("$out/tools/bin/boombox" --version) == "boombox 1.9.1-dev $commit" ]]
app="$out/Boombox Tools.app"
res="$app/Contents/Resources"
bin="$app/Contents/MacOS"
mkdir -p "$res" "$bin"
cp "$out/tools/bin/boombox" "$bin/"
cp "$out/tools/Resources/"*.js "$out/art/"{Mark.png,AppIcon.icns} "$res/"
cp -R gui/Locales "$res/"
sed -e "s/local.boombox.evaluation.cli/local.boombox.evaluation.gui$suffix/" -e 's/<string>boombox<\//<string>Boombox Tools<\//' -e '/<\/dict>/d' packaging/evaluation.plist > "$app/Contents/Info.plist"
cat >> "$app/Contents/Info.plist" <<INFO
<key>CFBundleExecutable</key><string>BoomboxGUI</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.9.1</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>ja</string></array>
<key>LSMinimumSystemVersion</key><string>27.3.1</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
INFO
printf 'let revision = "%s"\n' "$commit" > "$out/Revision.swift"
xcrun swiftc -module-cache-path "$PWD/build/evaluation-modules" -parse-as-library -swift-version 5 \
  -target arm64-apple-macosx27.3.1 -j 6 ${mode[@]+"${mode[@]}"} ${extra[@]+"${extra[@]}"} gui/*.swift "$out/Revision.swift" -o "$bin/BoomboxGUI"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
"$bin/boombox" --capabilities
