#!/bin/bash
# Run from Terminal, or open in Finder and paste the five values one per line.
set -euo pipefail
umask 077
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
base=$(cd "$(dirname "$0")/.." && pwd -P)
fail(){ echo "STOP: $*" >&2; exit 1; }
if (($# == 0)); then
    for prompt in 'Synthetic .app' 'Full commit' 'Language (ja/en)' 'Test directory (new or previously created here)' 'Isolated bin directory'; do
        read -r -p "$prompt > " value || exit 1
        set -- "$@" "$value"
    done
fi
[[ $# == 5 ]] || fail "Expected APP SHA ja|en RUN TOOL_BIN"
app=$1 sha=$2 lang=$3 run=$4 tools=$5
[[ $app == /*.app && $run == /* && $tools == /* && $tools != *:* && $sha =~ ^[a-f0-9]{40}$ ]] || fail "Use absolute paths and a full commit."
case $lang in ja|en) ;; *) exit 2;; esac
[[ -d $app && ! -L $app && ! -L $run && $tools != /opt/homebrew/bin ]] || fail "Check isolated directory paths."
bin="$app/Contents/MacOS"
cli="$bin/boombox"
[[ $(plutil -extract CFBundleIdentifier raw -o - "$app/Contents/Info.plist") == local.boombox.evaluation.gui.synthetic ]] || fail "Synthetic edition only"
[[ -z $(find "$app" -type l -print -quit) ]] || fail "Unexpected links in app"
codesign --verify --deep --strict "$app"
if pgrep -x BoomboxGUI >/dev/null; then fail 'Quit the running app before switching builds or sessions.'; fi
for name in ffmpeg ffprobe yt-dlp; do [[ -x "$tools/$name" ]] || fail "Missing $name"; done
if [[ ! -e $run ]]; then
    mkdir -m 700 "$run"
    mkdir -p "$run"/{home,tmp,music,cache,input,output,config/boombox-tools}
    echo "$sha" >"$run/.synthetic"
fi
cd "$run"
[[ -O . && -f .synthetic && $(cat .synthetic) == "$sha" && "$PWD" == "$(pwd -P)" ]] || fail 'Use a fresh directory for each build'
for d in home tmp music cache input output config config/boombox-tools; do
    [[ -d $d && ! -L $d && -O $d ]] || fail "Unsafe $d"
done
log=$(mktemp -d "$run/launch.XXXXXXXX")
echo "Session $run / $lang / $sha"
export PATH="$tools:$PATH" HOME="$run/home" TMPDIR="$run/tmp/" XDG_CONFIG_HOME="$run/config" XDG_CACHE_HOME="$run/cache" BOOMBOX_FIXTURE="$run/music"
unset BB_GUI_TEST BOOMBOX_TEST_VOLUME
shasum -a 256 "$cli" "$bin/BoomboxGUI" > "$log/build.sha256"
"$cli" --capabilities >"$log/cli.json"
jq -e --arg sha "$sha" --arg bin "$tools/" '.commit==$sha and .internal and .fixtures and .status=="ok" and
   (.tool_paths=={"ffmpeg":($bin+"ffmpeg"),"ffprobe":($bin+"ffprobe"),"yt-dlp":($bin+"yt-dlp")})' "$log/cli.json" >/dev/null || fail "Wrong build or dependencies"
if [[ ! -f sources.sha256 ]]; then
    uuidgen >music/library-id
    echo '[]' >music/catalog.json
    tone(){ local hz=$1; shift; ffmpeg -nostdin -n -v error -f lavfi -i "sine=frequency=$hz:sample_rate=44100:duration=2" "$@"; }
    tone 330 -c:a flac 'input/01 Amber.flac'
    tone 440 -c:a libmp3lame -b:a 128k 'input/02 Blue.mp3'
    tone 550 -c:a flac 'input/03 Coral.flac'
    chmod 444 input/*
    chmod 555 input
    bash "$base/gui-take.sh" generate "$run/music/take.m4a" >"$log/take.json"
    cp input/* music/
    jq -n '
      [{id:"a",title:"Amber",file:"01 Amber.flac",seconds:2},
       {id:"b",title:"Blue",file:"02 Blue.mp3",seconds:2},
       {id:"c",title:"Coral",file:"03 Coral.flac",seconds:2}] as $songs |
      [{kind:"playlist",id:"10",name:"Mix",tracks:$songs},
       {kind:"album",id:"11",name:"Colours",artist:"QA",tracks:[$songs|to_entries[]|.value+{track:(.key+1)}]},
       {kind:"playlist",id:"21",name:"Recording",tracks:[{id:"r",title:"Test tone",protected:true,seconds:180}]}]' >music/catalog.json
    shasum -a 256 input/* music/take.m4a >sources.sha256
fi
shasum -a 256 -c sources.sha256
bash "$base/gui-take.sh" check "$run/music/take.m4a" >"$log/verified.json"
[[ ! -L config/boombox-tools/gui.json ]] || fail 'Linked language preference'
printf '{"language":"%s"}\n' "$lang" >"$log/language.json"
mv -f "$log/language.json" config/boombox-tools/gui.json
"$cli" tracks list --format json >"$log/collections.json"
echo "$app" >"$log/app"
# Launch Services handles normal macOS checks. No alternate execution path.
open -W --env "PATH=$PATH" --env "HOME=$HOME" --env "TMPDIR=$TMPDIR" \
    --env "XDG_CONFIG_HOME=$XDG_CONFIG_HOME" --env "XDG_CACHE_HOME=$XDG_CACHE_HOME" \
    --env "BOOMBOX_FIXTURE=$BOOMBOX_FIXTURE" "$app" --args -AppleLanguages "($lang)" -ApplePersistenceIgnoreState YES
shasum -a 256 -c sources.sha256 >"$log/after"
