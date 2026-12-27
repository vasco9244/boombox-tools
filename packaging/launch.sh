#!/bin/bash
set -eu
entry=$(/bin/realpath "$0")
package=$(cd -P "${entry%/*}/.." && pwd -P)
name=${entry##*/}
BOOMBOX_DETAIL=normal
common_error= event_prefix=0
if [[ ${1:-} == --events ]]; then event_prefix=1; shift; fi
while (( $# )); do
    case $1 in
        --verbose|--quiet)
            if [[ $BOOMBOX_DETAIL != normal ]]; then common_error=detail; break; fi
            BOOMBOX_DETAIL=${1#--}; shift ;;
        *) break ;;
    esac
done
export BOOMBOX_DETAIL
failure() { printf 'ERROR %s\n' "$1" >&2; }
for opt in "$@"; do
    [[ $opt != -- ]] || break
    case $opt in
        --language|--language=*|--set-language|--set-language=*|--clear-language)
            # Native tracks rejects these before loading the catalog and
            # supplies the JSON error envelope when requested.
            if [[ $name != boombox-tracks || $event_prefix == 1 || ${1:-} == --help || ${1:-} == -h ]]; then
                common_error=obsolete
            fi ;;
    esac
    case "$name/$opt" in
        boombox-record/--list|boombox-export/--list|boombox-record/--devices|boombox-record/--direct|boombox-record/--device|boombox-record/--soundsource|boombox-record/--blackhole) common_error=obsolete ;;
    esac
done
if (( event_prefix )); then
    set -- --events "$@"
elif [[ -n $common_error ]]; then
    failure "Unsupported or conflicting options. Check --help."
    exit 2
fi
if [[ $# == 1 && $1 == --version ]]; then
    /usr/bin/jq -er --arg name "$name" '$name+" "+.version+" ("+.commit+")"' "$package/manifest.json"
    exit
fi
if [[ ${1:-} == -h || ${1:-} == --help ]]; then
    help="$package/Resources/help/$name.txt"
    case "$name" in
        boombox-import-*) [[ $# != 1 ]] || exec /bin/cat "$help" ;;
        *) exec /bin/cat "$help" ;;
    esac
fi
if [[ ${1:-} == --capabilities && $# == 1 ]]; then
    exec /usr/bin/jq -c --arg command "$name" '
        {"boombox-tracks":["selection"],"boombox-export":["plan","export"],
         "boombox-record":["plan","test","record","resume"],
         "boombox-config":["list","show","resolve","validate","check-medium"],
         "boombox-convert":["plan","convert"],"boombox-writesd":["plan"]} as $ops |
        {command:$command,version,commit,schemas,events:($ops[$command] // [])}' "$package/manifest.json"
fi
if [[ ${1:-} == --stream-worker && ( $name == boombox-convert || $name == boombox-writesd ) ]]; then
    failure "Invalid argument."
    exit 2
fi
events=0 invalid=0
if [[ ${1:-} == --events ]]; then events=1; shift; fi
for opt in "$@"; do
    [[ $opt != -- ]] || break
    case $opt in --events|--events=*|--capabilities|--capabilities=*) invalid=1 ;; esac
done
if (( events )); then
    case $name in
        boombox-tracks|boombox-record|boombox-export|boombox-config|boombox-convert|boombox-writesd)
            if [[ -n $common_error ]] || (( invalid )); then
                exec "$package/libexec/boombox-config" invalid "${name#boombox-}" "$common_error"
            fi
            set -- --events "$@" ;;
        *) failure 'Events are unavailable for this operation.'; exit 2 ;;
    esac
elif (( invalid )); then
    failure "Use --capabilities alone or --events once at the start."
    exit 2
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
    boombox-convert|boombox-writesd)
        if (( events )); then shift; exec "$package/libexec/boombox-config" bridge "$name" "$@"; fi
        exec "$package/libexec/$name" "$@" ;;
    boombox-config) exec "$package/libexec/boombox-config" config "$@" ;;
    boombox-record)
        ffmpeg=$(command -v ffmpeg) || { if (( events )); then exec "$package/libexec/boombox-config" missing record; fi; failure 'FFmpeg missing. Check PATH.'; exit 1; }
        app=MusicPlaylistRecorder
        set -- "$ffmpeg" "$@" ;;
    boombox-export) app=MusicPlaylistExporter ;;
    boombox-tracks) app=MusicTracks ;;
    boombox-orphans) app=MusicOrphans ;;
    *) exec "$package/libexec/$name" "$@" ;;
esac
exec "$package/Helpers/$app.app/Contents/MacOS/$app" "$@"
