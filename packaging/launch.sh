#!/bin/bash
set -eu
entry=$(/bin/realpath "$0")
package=$(cd -P "${entry%/*}/.." && pwd -P)
name=${entry##*/}
if [[ $# == 1 && $1 == --version ]]; then
    /usr/bin/jq -er --arg name "$name" '$name+" "+.version+" ("+.commit+")"' "$package/manifest.json"
    exit
fi
if [[ ${1:-} == -h || ${1:-} == --help ]]; then
    if [[ -f "$package/Resources/help/$name.txt" ]]; then
        case "$name" in
            boombox-import-*) [[ $# != 1 ]] || exec /bin/cat "$package/Resources/help/$name.txt" ;;
            *) exec /bin/cat "$package/Resources/help/$name.txt" ;;
        esac
    fi
fi
# Resolve dependencies once from absolute directories, including GUI launches.
# An absolute public entry in <prefix>/bin can locate its sibling dependencies
# even if the caller starts with a GUI-sized PATH.
public_bin=
case "$0" in /*/bin/*) public_bin=${0%/*} ;; esac
IFS=: read -r -a dirs <<< "${BOOMBOX_TOOLS_PATH:-${PATH:-}:$public_bin}:/usr/bin:/bin:/usr/sbin:/sbin"
PATH=
for dir in "${dirs[@]}"; do
    if [[ $dir == /* ]]; then PATH="${PATH:+$PATH:}$dir"; fi
done
export PATH
case "$name" in boombox-export|boombox-tracks) export COPYFILE_DISABLE=1 ;; esac
case "$name" in boombox-export|boombox-tracks|boombox-record|boombox-import-*|boombox-orphans) umask 077 ;; esac
case "$name" in
    boombox-config) exec "$package/libexec/boombox-config" config "$@" ;;
    boombox-record)
        ffmpeg=$(command -v ffmpeg) || { echo 'ERROR FFmpegが見つかりません。PATHを確認してください。' >&2; exit 1; }
        app=MusicPlaylistRecorder
        set -- "$ffmpeg" "$@" ;;
    boombox-export) app=MusicPlaylistExporter ;;
    boombox-tracks) app=MusicTracks ;;
    boombox-orphans) app=MusicOrphans ;;
    *) exec "$package/libexec/$name" "$@" ;;
esac
exec "$package/Helpers/$app.app/Contents/MacOS/$app" "$@"
