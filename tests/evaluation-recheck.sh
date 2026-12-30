#!/bin/bash
# Run each case in its own empty directory with the synthetic CLI only.
set -euo pipefail
umask 077
b=$1
[[ $b == /* && $2 == /* && ! -e $2 && ! -L $2 ]] || exit 2
"$b" --capabilities | jq -e '.fixtures and .internal and .version=="1.9.0-dev"' >/dev/null
mkdir "$2"; cd "$2"
export HOME=$PWD/home BOOMBOX_FIXTURE=$PWD/lib XDG_CONFIG_HOME=$PWD/config XDG_CACHE_HOME=$PWD/cache
mkdir home lib input; mkdir -p config/boombox-tools
printf sandbox >lib/library-id
echo '[]' >lib/catalog.json
cfg=config/boombox-tools/config.json
db=cache/boombox-tools/cache.sqlite3
pcm() { ffmpeg -v error -nostdin -xerror -i "$1" -map 0:a -c:a pcm_s32le -f hash -hash sha256 -; }
tags() { ffprobe -v error -show_format -of json "$1" | jq '.format.tags|with_entries(.key|=ascii_downcase)'; }
packets() { ffmpeg -v error -nostdin -i "$1" -map 0:a -c copy -f hash -hash sha256 -; }
make_input() {
    ffmpeg -v error -nostdin -f lavfi -i sine=f=398:d=2 -ar "${rate_hz:-44100}" -ac 2 -metadata title=Old -metadata artist=Band \
        -metadata album_artist=Band -metadata album=Album -metadata disc=2 -metadata track=4 -metadata comment="$1" -c:a flac input/a.flac
    chmod 400 input/a.flac
    shasum -a 256 input/a.flac >source.sha
    "$b" import input --events >import.events
    jq -se '.[-1].imported==1' import.events >/dev/null
    reg=$(jq -er '.[0].location' lib/registered.json)
    shasum -a 256 "$reg" lib/registered.json >lib.sha
    echo '[{"kind":"album","name":"Album","artist":"Band","id":"a","tracks":[{"title":"Old","id":"1","disc":2,"track":4,"seconds":2}]}]' >base
    cp base lib/catalog.json
}
write_pair() {
    mkdir "$1"
    "$b" write --album-id a --output "$1" --profile "$2" --format json >"$1.new"
    "$b" write --album-id a --output "$1" --profile "$2" --format json >"$1.retry"
    jq -e '.verified==1 and .new==1' "$1.new" >/dev/null
    jq -e '.verified==1 and .existing==1 and .new==0' "$1.retry" >/dev/null
    output="$1/$(jq -er '.items[0].relative_path' "$1.new")"
    [[ $(shasum -a 256 "$output"|cut -d' ' -f1) == "$(jq -r '.items[0].sha256' "$1.retry")" ]] || exit 1
    tags "$output" >"$1.tags"
    pcm "$output" >"$1.pcm"
}
profile() { "$b" config profile "$1" "{\"formats\":[\"$1\"]}" --format json >"$1.cfg"; }
fail=0
case "$3" in
68)
    make_input Notes
    pcm "$reg" >reg.pcm
    for codec in alac mp3 aac flac; do
        profile "$codec"
        for edit in same title disc artist all; do
            case $edit in
            same) change='.';;
            title) change='.[0].tracks[0].title="New"';;
            disc) change='del(.[0].tracks[0].disc)';;
            artist) change='del(.[0].artist)';;
            all) change='del(.[0].artist,.[0].tracks[0].disc)|.[0].name="Other"|.[0].tracks[0]+={title:"New",track:9}';;
            esac
            jq "$change" base >lib/catalog.json
            d=$codec-$edit
            write_pair "$d" "$codec"
            if ! jq -e --slurpfile c lib/catalog.json '$c[0][0] as $a | $a.tracks[0] as $t |
                .artist==$a.artist and .album_artist==$a.artist and .title==$t.title and .album==$a.name and
                .track==($t.track|tostring) and .disc==($t.disc|if . then tostring else null end)' "$d.tags" >/dev/null; then
                echo "FAIL tags $d"; fail=1
            fi
            if [[ $codec == alac || $codec == flac ]]; then cmp reg.pcm "$d.pcm"; fi
            if [[ $d == alac-same ]]; then cmp "$reg" "$output" || fail=1; fi
        done
    done
    # Even an exact copy with outdated album fields must be rejected.
    cp "$reg" "$output"
    if "$b" write --album-id a --profile flac --output flac-all --format json >stale; then fail=1; fi
    cmp "$reg" "$output"
    dest="alac-all/$(jq -r '.items[0].relative_path' alac-all.new)"
    cp "$reg" "$dest"
    if "$b" write --album-id a --profile alac --output alac-all --format json >old; then fail=1; fi
    cmp "$reg" "$dest"
    shasum -a 256 -c source.sha lib.sha
    ;;
69)
    rate_hz=48000
    make_input ''
    for mode in explicit implicit upper fixed256 fixed128 limited; do
        case $mode in
        explicit) extra='{"quality":"V0"}';;
        implicit) extra='{}';;
        upper) extra='{"quality":"V0","max_bitrate":320}';;
        fixed256) extra='{"bitrate":256}';;
        fixed128) extra='{"bitrate":128,"max_bitrate":128}';;
        limited) extra='{"max_bitrate":128}';;
        esac
        jq -n --argjson e "$extra" '{schema_version:1,default_profile:"P",profiles:{P:({format:"mp3"}+$e)}}' >"$cfg"
        "$b" config migrate --format json >"$mode.cfg"
        mkdir "$mode-plan"
        if [[ $mode == limited ]]; then
            if "$b" write Album --output "$mode-plan" --dry-run --format json >limited.plan; then fail=1; fi
            jq -e '.profiles.P.needs_review==true' "$cfg" >/dev/null || fail=1
            continue
        fi
        "$b" write Album --output "$mode-plan" --dry-run --format json >"$mode.plan"
        write_pair "$mode" P
        if [[ $mode == fixed* ]]; then
            rate=${mode#fixed}
            args=(-b:a "${rate}k")
            jq -e --argjson r "$rate" '.items[0].output_audio.bitrate_kbps==$r' "$mode.plan" "$mode.new" >/dev/null || fail=1
        else
            args=(-q:a 0)
            jq -e '.items[0].output_audio|.quality=="V0" and .bitrate_kbps==null' "$mode.plan" >/dev/null || fail=1
            jq -e '.items[0].output_audio.quality=="V0"' "$mode.new" >/dev/null || fail=1
        fi
        ffmpeg -v error -nostdin -i "$reg" -map 0:a -c:a libmp3lame "${args[@]}" "$mode.mp3"
        packets "$mode.mp3" >"$mode.reference"
        packets "$output" >"$mode.packets"
        if ! cmp "$mode.reference" "$mode.packets"; then echo "FAIL $mode"; fail=1; fi
    done
    shasum -a 256 -c source.sha lib.sha
    ;;
70)
    printf '%s' '{"schema_version":1,"profiles":{"P":{"format":"mp3"}},"default_profile":"P"}' >template
    for enc in UTF-16LE UTF-16BE UTF-32LE UTF-32BE; do
        printf '\357\273\277' | cat - template | iconv -f UTF-8 -t "$enc" >"$enc"
        iconv -f UTF-8 -t "$enc" template >"$enc-bare"
    done
    printf '"\377"' >invalid
    LC_ALL=C sed 's/"P"/"xx"/g' template | LC_ALL=C tr x '\377' >bad-utf8
    for n in 1048575 1048576 1048577; do
        cp template "$n"
        printf '%*s' "$((n-$(wc -c <template)))" '' >>"$n"
        test "$(wc -c <"$n")" -eq "$n"
    done
    for sample in UTF-* bad-utf8 invalid 1048575 1048576 1048577; do
        for op in migrate import export show set; do
            key=$sample-$op
            args=("$op")
            if [[ $op == set ]]; then args+=(playlist_album_artist DJ); fi
            if [[ $op == import ]]; then cp template "$cfg"; args+=("$sample"); else cp "$sample" "$cfg"; fi
            if [[ $op == export ]]; then args+=("$key.export"); fi
            cp "$cfg" before; cp "$sample" original
            rc=0
            "$b" config "${args[@]}" --format json >"$key.json" || rc=$?
            echo "$key $rc" >>results
            cmp "$sample" original
            if [[ $sample == 1048575 || $sample == 1048576 ]]; then
                [[ $rc == 0 ]] || fail=1
                if [[ $op == export ]]; then jq -e '.schema_version==2' "$key.export" >/dev/null; fi
            elif [[ $rc == 0 || -e $key.export ]] || ! cmp -s before "$cfg"; then
                echo "FAIL $key"; fail=1
            fi
        done
    done
    ;;
71)
    for note in lf crlf cr double only blank spaces old plain; do
        mkdir "$note"; cd "$note"
        export HOME=$PWD/home BOOMBOX_FIXTURE=$PWD/lib XDG_CONFIG_HOME=$PWD/config XDG_CACHE_HOME=$PWD/cache
        mkdir home lib input; echo demo >lib/library-id
        case $note in
        lf) s=$'text\n';; crlf) s=$'text\r\n';; cr) s=$'text\r';; double) s=$'text\n\n';; only) s=$'\n';;
        blank) s='';; spaces) s=$' note\n  \t  ';; old) s="boombox-tools:file:$(printf '%064d' 1)";; plain) s=Notes;;
        esac
        make_input "$s"
        tags input/a.flac >input.tags
        tags "$reg" >reg.tags
        for codec in alac mp3; do
            profile "$codec"; write_pair "$codec-out" "$codec"
            for f in input.tags reg.tags "$codec-out.tags"; do
                if ! jq -e --arg v "$s" '(.comment//"")==$v' "$f" >/dev/null; then echo "FAIL $note $f"; fail=1; fi
            done
        done
        "$b" import input --format json | jq -e '.existing==1' >/dev/null
        shasum -a 256 -c source.sha lib.sha
        cd ..
    done
    ;;
72)
    make_input Notes
    test -f "$db"
    sqlite3 "$db" 'select * from imports' >history
    test "$(wc -l <history)" -eq 1
    jq -e 'all(.[]; has("marker")|not)' lib/registered.json
    tags "$reg" | jq -e '.comment=="Notes"'
    ;;
*) exit 2;;
esac
test "$fail" = 0
echo "PASS $3"
