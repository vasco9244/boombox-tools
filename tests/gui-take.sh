#!/bin/bash
# Shared by the interactive evaluation kit and GUI integration tests.
set -euo pipefail
umask 077
[[ $# == 2 && $2 == /* ]] || exit 2
case $1 in
    generate)
        [[ ! -e $2 && ! -L $2 ]] || { echo "Refusing to replace an existing take." >&2; exit 1; }
        ffmpeg -nostdin -n -v error -f lavfi -i sine=frequency=220:sample_rate=44100:duration=180 \
            -c:a alac -sample_fmt s32p -bits_per_raw_sample 24 "$2"
        ;;
    check) ;;
    *) exit 2 ;;
esac
[[ -f $2 && ! -L $2 ]] || { echo "Missing or linked fixture take." >&2; exit 1; }
probe=$(ffprobe -v error -show_entries stream=codec_type,codec_name,bits_per_raw_sample,duration,duration_ts,time_base -of json "$2")
printf '%s\n' "$probe"
if ! jq -e '
    .streams | length==1 and (.[0] |
        (.time_base|split("/")|map(tonumber)) as $tb |
        .codec_type=="audio" and .codec_name=="alac" and
        (.bits_per_raw_sample|tonumber)==24 and (.duration|tonumber)==180 and
        ($tb|length)==2 and $tb[0]>0 and $tb[1]>0 and .duration_ts*$tb[0]==180*$tb[1])
' <<<"$probe" >/dev/null; then
    echo "Invalid fixture. Expected one 24-bit ALAC track of exactly 180 seconds." >&2
    jq -c '.streams' <<<"$probe" >&2
    exit 1
fi
