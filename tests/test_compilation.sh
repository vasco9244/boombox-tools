#!/bin/bash
# Exercise both packaged producers, the config file and the actual encoders.
set -euo pipefail
bin=$(cd "${BOOMBOX_TEST_PACKAGE:?}/bin" && pwd -P)
work=$(mktemp -d "${TMPDIR:-/tmp}/compilation.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'echo "compilation failed at $LINENO" >&2' ERR
cd "$work"
export XDG_CONFIG_HOME=$PWD/config
mkdir -p config/boombox-tools fixtures
cfg() { "$bin/boombox-config" "$@"; }
file=config/boombox-tools/config.json
echo '{"schema_version":1,"profiles":{"A":{"format":"mp3"},"B":{"format":"flac"}},"default_profile":"A"}' > "$file"
cfg --preferences | jq -e '.language=="auto" and .playlist_album_artist=="Various Artists" and (.artist_configured|not)'
artist='DJ "One" 夏'
album='春 / 夏 #1'
cfg --playlist-album-artist "$artist"
cfg --set-language en
cfg --use B
cfg --preferences | jq -e --arg a "$artist" '.language=="en" and .playlist_album_artist==$a'
cfg --clear-language
cfg --use A
jq -e '(.profiles|length)==2 and .default_profile=="A" and .playlist_album_artist!=null' "$file"
ff() { ffmpeg -nostdin -v error -xerror -n "$@"; }
for i in 1 2 3 4; do
    ff -f lavfi -i "color=0x${i}03456:s=80x80" -frames:v 1 "fixtures/$i.jpg"
    ff -f lavfi -i "sine=frequency=$((200*i)):duration=1" -i "fixtures/$i.jpg" -map 0:a -map 1:v \
      -c:a alac -c:v copy -disposition:v attached_pic -metadata title="Song $i" -metadata artist="Artist $i" \
      -metadata album="Album $i" -metadata track=9 -metadata disc=2 "fixtures/$i.m4a"
done
shasum -a 256 fixtures/*.m4a >before
jq -n --arg album "$album" '[{id:"AB",kind:"playlist",name:$album,tracks:[(1,2,3,4,1) as $i |
    {id:($i|tostring),title:"Song \($i)",seconds:1,file:"\($i).m4a",protected:($i%2==0)}]}]' >original
run() { "$bin/boombox-$1" --self-test-catalog "$work/fixtures" --playlist-id AB --output "$2"; }
audio() { ff -i "$1" -map 0:a -c copy -f hash -hash sha256 -; }
tags() {
    local path=$1 num=$2 i=$3
    ffprobe -v error -show_entries format_tags -of json "$path" | jq -e --arg a "$artist" --arg b "$album" --arg n "$num/5" --arg i "$i" '
       .format.tags|with_entries(.key|=ascii_downcase)|
       .album==$b and .album_artist==$a and .compilation=="1" and .disc=="1/1" and .track==$n and
       .title=="Song "+$i and .artist=="Artist "+$i' >/dev/null
    ff -i "$path" -map 0:v -c copy -frames:v 1 -f image2pipe - | cmp - "fixtures/$i.jpg"
}
for dir in forward reverse; do
    mkdir "$dir"; cp original fixtures/catalog.json
    echo 'old list' > "$dir/playlist-AB.m3u8"
    cfg --playlist-album-artist "$artist"
    for producer in export record; do
        "$bin/boombox-$producer" --verbose --self-test-catalog "$work/fixtures" --dry-run --playlist-id AB --output "$dir" >preview 2>details
        [[ $(grep -Fc '] ID ' details) == 5 ]]
    done
    if [[ $dir == forward ]]; then run export "$dir"; else run record "$dir"; fi
    jq '.[0].name="renamed"' original >fixtures/catalog.json
    cfg --playlist-album-artist Other
    if [[ $dir == forward ]]; then run record "$dir"; else run export "$dir"; fi
    [[ $(cat "$dir/playlist-AB.m3u8") == 'old list' && $(find "$dir" -name '*.m3u8'|wc -l) -eq 1 ]]
    for n in {1..5}; do
        i=$n; if (( n==5 )); then i=1; fi
        path="$dir/00$n Song $i.m4a"
        tags "$path" "$n" "$i"
        [[ $(audio "$path") == "$(audio fixtures/$i.m4a)" ]]
        [[ $(shasum -a 256 <"$path") == "$(jq -r --arg k "00$n" '.completed[$k].sha256' "$dir/.playlist-AB.json")  -" ]]
    done
done
for f in forward/*.m4a; do cmp "$f" "reverse/${f#*/}"; done
cfg --clear-playlist-album-artist
for fmt in mp3 aac flac alac; do
    mkdir "$fmt"; cp 'forward/001 Song 1.m4a' "$fmt/song.m4a"
    (cd "$fmt"; "$bin/boombox-convert" --format "$fmt")
    tags "$fmt"/converted/song.* 1 1
    if [[ $fmt == alac ]]; then cmp "$fmt/song.m4a" "$fmt/converted/song.m4a"; fi
done
shasum -a 256 -c before
# Identical ALAC packets with and without old values, in both metadata layouts.
cfg --playlist-album-artist TestDJ
for values in old blank; do
    fields=(-metadata title=Moon -metadata artist=Artist -metadata comment=Preserved -metadata custom_note=PreserveMe)
    if [[ $values == old ]]; then
        fields+=(-metadata album=Old -metadata album_artist=OldArtist -metadata compilation=0 -metadata track=9/14 -metadata disc=2/2)
    fi
    for layout in standard mdta; do
        flags=+faststart
        if [[ $layout == mdta ]]; then flags=+use_metadata_tags; fi
        ff -i fixtures/1.m4a -map 0:a -map_metadata -1 -c:a copy "${fields[@]}" -movflags "$flags" "fixtures/$layout-$values.m4a"
    done
done
shasum -a 256 fixtures/*.m4a > before
jq -n '[{id:"AB",kind:"playlist",name:"NewMix",tracks:[
    ("standard-old","mdta-old","standard-blank","mdta-blank") as $f |
    {id:$f,title:"Moon",file:($f+".m4a"),seconds:1}]}]' > fixtures/catalog.json
for lang in ja en; do
    rc=0
    "$bin/boombox-export" --language "$lang" --self-test-catalog "$work/fixtures" --playlist-id AB --output layouts 2>layout.log || rc=$?
    [[ $rc == 1 && $(grep -Ec '^00[24] ERROR .*mdta' layout.log) == 2 ]]
    [[ ! -e 'layouts/002 Moon.m4a' && ! -e 'layouts/004 Moon.m4a' && ! -e layouts/.playlist-AB.copies.json ]]
    jq -e '(.completed|keys)==["001","003"]' layouts/.playlist-AB.json >/dev/null
    if [[ $lang == ja ]]; then
        shasum -a 256 layouts/*.m4a layouts/.playlist-AB.json > kept
    else
        shasum -a 256 -c kept
    fi
done
for n in 1 3; do
    path="layouts/00$n Moon.m4a"
    ffprobe -v error -show_entries format_tags -of json "$path" | jq -e --arg n "$n/4" '
        .format.tags | .album=="NewMix" and .album_artist=="TestDJ" and .compilation=="1" and
        .track==$n and .disc=="1/1" and .title=="Moon" and .artist=="Artist" and .comment=="Preserved"' >/dev/null
    [[ $(audio "$path") == "$(audio fixtures/1.m4a)" ]]
done
# Reject original mdta before a trim can silently remove custom metadata.
ff -f lavfi -i 'sine=frequency=441:duration=3' -c:a alac -metadata album=Old \
    -metadata custom_note=PreserveMe -movflags +use_metadata_tags fixtures/trim.m4a
ffprobe -v error -show_entries format_tags=custom_note -of json fixtures/trim.m4a |
    jq -e '.format.tags.custom_note=="PreserveMe"' >/dev/null
shasum -a 256 fixtures/trim.m4a > trim.before
cp fixtures/catalog.json layouts.json
jq '.[0].tracks |= [.[0]+{file:"trim.m4a",seconds:3,start:0.5,stop:2.5}]' layouts.json > fixtures/catalog.json
rc=0
run export trimmed 2>trim.err || rc=$?
[[ $rc == 1 && -z $(find trimmed -name '*.m4a' -o -name '*-trim.log') ]]
grep -Fq mdta trim.err
jq -e '.completed=={}' trimmed/.playlist-AB.json >/dev/null
shasum -a 256 -c trim.before

# Reconstruct an old receipt whose hash and checksum really match a
# keyed movie. Metadata evidence is required even when both hashes match.
cp layouts.json fixtures/catalog.json
mkdir legacy
cp layouts/*.m4a legacy/
cp fixtures/mdta-old.m4a 'legacy/002 Moon.m4a'
sha=$(shasum -a 256 < 'legacy/002 Moon.m4a' | awk '{print $1}')
jq -cS --arg hash "$sha" 'del(.checksum) | .completed["002"]={filename:"002 Moon.m4a",sha256:$hash}' \
    layouts/.playlist-AB.json > unsigned
checksum=$(tr -d '\n' < unsigned | shasum -a 256 | awk '{print $1}')
jq --arg checksum "$checksum" '.checksum=$checksum' unsigned > legacy/.playlist-AB.json
shasum -a 256 legacy/.playlist-AB.json legacy/*.m4a > legacy.before
for kind in export record; do
    rc=0
    "$bin/boombox-$kind" --self-test-catalog "$work/fixtures" --playlist-id AB --output legacy --dry-run 2>legacy.err || rc=$?
    [[ $rc == 1 ]]
    grep -Fq mdta legacy.err
    rc=0
    run "$kind" legacy 2>legacy.err || rc=$?
    [[ $rc == 1 ]]
    grep -Fq mdta legacy.err
    shasum -a 256 -c legacy.before
done
echo 'PASS mdta before trim, intact custom tag, matching legacy receipt refused'

# An independent reader reporting a conflicting album must stop publication.
mkdir probe
cat > probe/ffprobe <<'SH'
#!/bin/bash
echo '{"format":{"tags":{"album":"Old;NewMix","album_artist":"TestDJ","track":"1/1","disc":"1/1","compilation":"1"}}}'
SH
chmod +x probe/ffprobe
jq '.[0].tracks |= .[:1]' fixtures/catalog.json > single
mv single fixtures/catalog.json
rc=0
BOOMBOX_TOOLS_PATH="$work/probe:$PATH" run export conflict || rc=$?
[[ $rc == 1 && -z $(find conflict -name '*.m4a' -o -name '.tags-*') ]]
jq -e '.completed=={}' conflict/.playlist-AB.json >/dev/null
shasum -a 256 -c before
cp original fixtures/catalog.json
cfg --clear-playlist-album-artist
echo 'PASS standard M4A, mdta refusal, independent tag check and preserved originals and completions'
mkdir version-one
echo '{"format":1,"playlistID":"AB"}' > version-one/.playlist-AB.json
if run export version-one; then exit 1; fi
[[ -z $(find version-one -name '*.m4a') ]]
echo 'PASS five occurrences, dual order, frozen names, settings, packets, cover, hash, four formats, legacy refusal'
