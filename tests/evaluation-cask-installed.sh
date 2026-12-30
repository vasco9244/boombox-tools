#!/bin/bash
# Inspect an isolated Cask before the first GUI launch. No installation or approvals here.
set -euo pipefail
umask 077
[[ $# == 5 ]] || { echo "Usage: $0 PREFIX APPDIR SOURCE_APP COMMIT NEW_DIR" >&2;exit 2; }
prefix=$1 apps=$2 src=$3 commit=$4 out=$5
[[ $prefix == /* && $apps == /* && $src == /* && $out == /* && ! -e $out && ! -L $out && $commit =~ ^[a-f0-9]{40}$ ]] || exit 1
prefix=$(realpath "$prefix")
apps=$(realpath "$apps")
[[ $prefix != /opt/homebrew && $prefix != /usr/local && $apps != /Applications && $apps != "$HOME/Applications" ]] || exit 1
app="$apps/Boombox Tools.app"
bin=$app/Contents/MacOS
link=$prefix/bin/boombox
[[ -d $prefix/Caskroom/boombox-tools-evaluation && -d $app && ! -L $app && -L $link ]] || exit 1
target=$(realpath "$link")
[[ $target == "$bin/boombox" ]] || { echo 'STOP unexpected Cask link target.' >&2; exit 1; }
mkdir "$out"
cd "$out"
diff -rq "$src" "$app"
codesign --verify --deep --strict "$app"
codesign --verify --strict "$bin/boombox"
xattr -p com.apple.quarantine "$app" >quarantine
xattr -p local.boombox.evaluation.prefix "$app" >installer-prefix
test "$(realpath "$(cat installer-prefix)")" = "$prefix"
ls -l "$link" >link.txt
mkdir home cache config
export HOME=$PWD/home XDG_CONFIG_HOME=$PWD/config XDG_CACHE_HOME=$PWD/cache
export PATH="$prefix/bin:/usr/bin:/bin:/usr/sbin:/sbin"
unset BOOMBOX_FIXTURE BOOMBOX_TEST_VOLUME BB_GUI_TEST
timed(){
    local tag=$1 rc=0
    shift
    TIMEFORMAT='%3R'
    { time /usr/bin/timeout -k 2 15 "$@" >"$tag.out" 2>"$tag.err"; } 2>"$tag.time" || rc=$?
    printf '%s\t%d\t%s\n' "$tag" "$rc" "$(tail -1 "$tag.time")" |tee -a result.tsv
    return "$rc"
}
policy=0
timed policy /usr/sbin/spctl --assess --type execute -vv "$app" || policy=$?
# Stop at the first failed launch. Never retry a system prompt or grant an exception.
launch(){
    local rc=0
    timed "$@" || rc=$?
    if ((rc)); then
        printf 'STOP %s failed (%d). Check the recorded error and any macOS alert.\n' "$1" "$rc" >&2
        echo 'If blocked, dismiss the denial with Done. Ask the owner to review this app under Privacy & Security. No automatic retry.' >&2
        exit "$rc"
    fi
}
launch version "$link" --version
test "$(cat version.out)" = "boombox 1.9.0-dev $commit"
for method in link bundled;do
    exe=$link
    if [[ $method == bundled ]];then exe=$bin/boombox;fi
    launch "$method" "$exe" --capabilities
    jq -eS --arg h "$commit" '
        if (.status=="ok" and .commit==$h and .version=="1.9.0-dev" and
            .internal and .tools.ffmpeg and .tools.ffprobe and .tools["yt-dlp"] and
            (.operations|sort)==["config","import","orphans","prepare","tracks","write"])
        then del(.run_id) else error("invalid capabilities") end' "$method.out" >"$method.json"
done
cmp link.json bundled.json
for name in ffmpeg ffprobe yt-dlp;do
    test "$(jq -r --arg n "$name" '.tool_paths[$n]' link.json)" = "$prefix/bin/$name"
    realpath "$prefix/bin/$name" >>tools.txt
done
for name in config import tracks orphans prepare write;do
    launch "$name" "$link" "$name" --help
    test -s "$name.out"
done
echo "PASS installed command checks"
if ((policy)); then
    echo 'Gatekeeper assessment did not pass. Record any user-authorized operation separately.' >&2
    exit "$policy"
fi
echo 'PASS installed CLI; verify Finder launch separately.'
