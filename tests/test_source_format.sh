#!/bin/bash
# Exercise the packaged lookup with actual encoded files and a synthetic library.
set -euo pipefail
bin="${BOOMBOX_TEST_PACKAGE:?}/bin/boombox-tracks"
work=$(mktemp -d "${TMPDIR:-/tmp}/source-format.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
cd "$work"
# Columns: input, sample rate, encoder, encoder input precision.
while read -r file rate codec precision; do
    ffmpeg -nostdin -v error -f lavfi -i "sine=sample_rate=$rate:duration=0.125" \
        -c:a "$codec" -sample_fmt "$precision" "$file"
done <<'FILES'
CD.m4a 44100 alac s16p
Studio.flac 96000 flac s32
Mix.aiff 48000 pcm_s24be s32
Integer.wav 48000 pcm_s32le s32
Float.wav 48000 pcm_f32le flt
Lossy.m4a 44100 aac fltp
FILES
printf 'incomplete' > Broken.m4a
mkdir Unavailable.movpkg
jq -n '
    ["CD.m4a","Studio.flac","Mix.aiff","Integer.wav","Float.wav","Lossy.m4a",
     "Broken.m4a","Missing.wav","Unavailable.movpkg",null,null,"CD.m4a"] |
    to_entries | map(.key as $i | {file:.value,title:(.value // ("Cloud" + ($i|tostring))),
        id:("00000000000000" + ((100+$i)|tostring)[1:]), disc:1,track:(12-$i),seconds:0.125,
        protected:($i>=8 and $i<=10), librarySampleRate:(if $i==9 then 48000 elif $i==11 then 96000 else 0 end)}) as $rows |
    [{kind:"playlist",name:"Fixture",id:"00000000000000A1",tracks:$rows},
     {kind:"album",name:"Fixture",id:"00000000000000B1",tracks:$rows}]' > catalog.json
cat > expected.tsv <<'EXPECTED'
1	CD.m4a	44.1 kHz	16 bit	Integer PCM
2	Studio.flac	96 kHz	24 bit	Integer PCM
3	Mix.aiff	48 kHz	24 bit	Integer PCM
4	Integer.wav	48 kHz	32 bit	Integer PCM
5	Float.wav	48 kHz	32 bit	Floating-point PCM
6	Lossy.m4a	44.1 kHz	unknown	unknown
7	Broken.m4a	unknown	unknown	unknown
8	Missing.wav	unknown	unknown	unknown
9	Unavailable.movpkg	unknown	unknown	unknown
10	Cloud9	48 kHz	unknown	unknown
11	Cloud10	unknown	unknown	unknown
12	CD.m4a	44.1 kHz	16 bit	Integer PCM
EXPECTED
jq -n '[[44100,16,"integer"],[96000,24,"integer"],[48000,24,"integer"],[48000,32,"integer"],
        [48000,32,"float"],[44100,null,null],[null,null,null],[null,null,null],[null,null,null],
        [48000,null,null],[null,null,null],[44100,16,"integer"]]' > expected.json
query() { "$bin" --self-test-catalog "$work" "$@" </dev/null; }
for kind in playlist album; do
    query --format json "--$kind" Fixture > "$kind.json"
    jq -e --slurpfile catalog catalog.json --slurpfile expected expected.json --arg kind "$kind" '
        ($catalog[0][]|select(.kind==$kind)|.tracks) as $tracks |
        (if $kind=="album" then $tracks|sort_by(.track) else $tracks end) as $ordered |
        (.data.items|length) == ($ordered|length) and
        all(.data.items | to_entries[]; .key as $i | .value as $row | $ordered[$i] as $src |
            ($row | has("source_sample_rate_hz") and has("source_bit_depth") and has("source_sample_format")) and
            [$row.ordinal,$row.id,$row.title,$row.disc,$row.track,$row.duration_seconds] ==
            [$i+1,$src.id,$src.title,$src.disc,$src.track,$src.seconds] and
            [$row.source_sample_rate_hz,$row.source_bit_depth,$row.source_sample_format] == $expected[0][12-$src.track])' "$kind.json" >/dev/null
    query --format tsv "--$kind" Fixture > "$kind.tsv"
    awk -F '\t' 'BEGIN {OFS=FS} $1~/^[0-9]+$/ {print $10,$11}' "$kind.tsv" > action-columns
    jq -r '.data.items[] | [.action,.reason//""] | @tsv' "$kind.json" | cmp - action-columns
    # The first nine columns of each data row also have an independent file-based oracle.
    awk -F '\t' 'NR==1 || $1~/^[0-9]+$/' "$kind.tsv" | cut -f1-9 > "$kind-source-columns"
done
{ printf 'No\tTitle\t元音源の周波数\tビット深度\tサンプル形式\t演奏時間（秒）\tID\tDisc\tTrack\n'
  awk '{printf "%s\t0.125\t%016d\t1\t%d\n",$0,NR-1,13-NR}' expected.tsv
} | cmp - playlist-source-columns
{ printf 'No\tDisc\tTrack\tTitle\t元音源の周波数\tビット深度\tサンプル形式\t演奏時間（秒）\tID\n'
  awk -F '\t' '{row[NR]=$2 FS $3 FS $4 FS $5} END {
      for(i=1;i<=NR;i++) printf "%d\t1\t%d\t%s\t0.125\t%016d\n",i,i,row[NR-i+1],NR-i
  }' expected.tsv
} | cmp - album-source-columns
[[ ! -e recording.lock ]]
echo 'PASS source format: lossless rates and depths, integer/float PCM, AAC and library-only rates, missing values, playlist and album order'
