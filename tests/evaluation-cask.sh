#!/bin/bash
# Offline regression. Only accepts existing local, ad hoc signed evaluation builds.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
[[ $# == 3 && $3 == /* && ! -e $3 && ! -L $3 ]] || exit 1
root=$3
mkdir "$root"
tool=scripts/evaluation-cask.sh
for kind in normal fixture; do
    if [[ $kind == normal ]];then dir=$1; id=local.boombox.evaluation.gui; else dir=$2; id=local.boombox.evaluation.gui.synthetic;fi
    app="$dir/Boombox Tools.app"
    [[ $(plutil -extract CFBundleIdentifier raw -o - "$app/Contents/Info.plist") == "$id" ]] || exit 1
    codesign -dv --verbose=3 "$app" 2>&1 |grep '^Signature=adhoc$' >/dev/null
    if bash "$tool" package "$app" "$root/$kind-unsafe" 1 >"$root/$kind.err" 2>&1;then exit 1;fi
    grep -F 'Developer ID Application signature required' "$root/$kind.err"
    test ! -e "$root/$kind-unsafe"
    stage="$root/$kind local"
    bash "$tool" diagnostic "$app" "$stage" 1
    (cd "$stage";shasum -a 256 -c SHA256SUMS)
    file="$stage/Casks/boombox-tools-evaluation.rb"
    grep -Fq '%20local/' "$file"
    grep -Fq 'depends_on arch: :arm64' "$file"
    for name in ffmpeg yt-dlp;do grep -Fq "depends_on formula: \"$name\"" "$file";done
    [[ $(grep -c '^  binary ' "$file") == 1 && $(grep -c '^  app ' "$file") == 1 ]] || exit 1
    grep -Fq 'binary "#{appdir}/Boombox Tools.app/Contents/MacOS/boombox"' "$file"
    grep -Fq 'postflight_steps do' "$file"
    grep -Fq '"local.boombox.evaluation.prefix", "#{HOMEBREW_PREFIX}", installed_app' "$file"
    blob=$stage/boombox-tools-evaluation-1.9.1-dev.1.zip
    grep -Fq "sha256 \"$(shasum -a 256 "$blob" |cut -d' ' -f1)\"" "$file"
    ditto -xk "$blob" "$root/$kind-copy"
    restored="$root/$kind-copy/Boombox Tools.app"
    diff -rq "$app" "$restored"
    codesign --verify --strict --deep "$restored"
    # An otherwise intact bundle may never contain the test launcher.
    cp tests/launcher/launch.command "$restored/Contents/Resources/launch.command"
    if bash "$tool" diagnostic "$restored" "$root/$kind-stray" 2 >"$root/$kind-stray.log" 2>&1; then exit 1; fi
    grep -q 'Unexpected bundle contents' "$root/$kind-stray.log"
    mv "$restored/Contents/Resources/launch.command" "$root/$kind-stray.command"
    codesign --verify --strict --deep "$restored"
    ln -s "$restored" "$root/$kind-alias"
    if bash "$tool" diagnostic "$restored" "$root/$kind-alias/invalid" 1;then exit 1;fi
    [[ ! -e "$restored/invalid" ]] || exit 1
    if bash "$tool" diagnostic "$app" "$stage" 2; then exit 1;fi
    (cd "$stage";shasum -a 256 -c SHA256SUMS)
    # A second, byte-identical copy must not be accepted as this Cask's executable.
    prefix="$root/$kind-prefix"
    mkdir -p "$prefix/bin" "$prefix/Caskroom/boombox-tools-evaluation"
    ln -s "$app/Contents/MacOS/boombox" "$prefix/bin/boombox"
    if bash tests/evaluation-cask-installed.sh "$prefix" "$root/$kind-copy" "$app" \
        1111111111111111111111111111111111111111 "$root/$kind-launch" >"$root/$kind-link.log" 2>&1;then exit 1;fi
    grep -Fq 'unexpected Cask link target' "$root/$kind-link.log"
    test ! -e "$root/$kind-launch"
    echo "PASS $kind signed content, app, link, dependencies, checksum, no overwrite"
done
# Exercise the actual generated check against local boundary cases.
check=$(grep -F 'run "/bin/bash"' "$file" |cut -d"'" -f2)
[[ $check == IFS=* ]] || exit 1
command_text='$(/usr/bin/sw_vers -productVersion)'
[[ $check == *"$command_text"* ]] || exit 1
for v in 27.2.9 27.3 27.3.0 27.3.1 27.3.2 27.4 28.0; do
    code=0
    /bin/bash -c "${check/$command_text/$v}" || code=$?
    case $v in
       27.2.9|27.3|27.3.0) test "$code" = 1;;
       *) test "$code" = 0;;
    esac
    printf 'PASS macOS %s exit %d\n' "$v" "$code"
done
printf 'damage' >>"$restored/Contents/Resources/Mark.png"
if bash "$tool" diagnostic "$restored" "$root/rejected" 2;then exit 1;fi
[[ ! -e "$root/rejected" ]] || exit 1
echo "PASS damaged bundle rejected"
bash tests/evaluation-tools.sh "$2" "$root/dependencies"
