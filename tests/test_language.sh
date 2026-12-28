#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
pkg=${BOOMBOX_TEST_PACKAGE:?}
bin=$pkg/bin
work=$(mktemp -d "$root/build/tests/lang.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'echo "language test line $LINENO" >&2' ERR
cd "$work"
export HOME="$work/home" XDG_CONFIG_HOME="$work/config"
mkdir "$HOME" fixture
reject() { local r=0; "$@" >out 2>err || r=$?; [[ $r == 2 ]] || exit 1; }
cfg=$bin/boombox-config
export LC_MESSAGES=ja_JP.UTF-8 LANG=en_US.UTF-8
unset LC_ALL
for entry in "$bin"/*; do
    LC_ALL=ja_JP.UTF-8 BOOMBOX_UI=ja "$entry" --help >ja
    LC_ALL=en_US.UTF-8 "$entry" --help >en
    cmp ja en
    grep -Fq Example: en
    grep -Fq -- --quiet en
    grep -Fq -- "${entry##*/}" en
    jq -Rse 'test("[ぁ-んァ-ヶ一-龯]")|not' en
    LC_ALL=C "$entry" --help | cmp - en
    for lang in en ja auto; do reject "$entry" --language "$lang" --help; done
    for lang in en ja; do LANG="$lang" "$entry" --capabilities >"caps-$lang"; done
    cmp caps-en caps-ja
done
reject "$bin/boombox-tracks" --format json --language en --list
jq -e '.type=="result" and .data.exit_code==2 and .data.errors[0].code=="usage.invalid"' out >/dev/null
[[ ! -s err ]] || exit 1
reject "$cfg" --set-language en
reject "$cfg" --clear-language
reject "$cfg" --language xx
reject "$cfg" --verbose --quiet --help
# A leading --events commits the launcher to a complete failure stream,
# including retired language flags and conflicting detail options.
common_failure() {
    local entry=$1 option=$2
    shift 2
    reject "$entry" --events "$@"
    [[ $(wc -l <out) -eq 3 ]] || exit 1
    jq -es --arg command "${entry##*/}" --arg option "$option" '
        .[0].run_id as $id |
        ($id|length)>0 and all(.[]; .command==$command and .schema_version=="2.0" and .run_id==$id)
        and map(.seq)==[1,2,3] and map(.type)==["started","error","result"]
        and .[0].data.operation=="invalid"
        and (.[1].data | .code=="usage.invalid" and .retryable==false
             and (.message|contains($option)) and (.message|test("[ぁ-んァ-ヶ一-龯]")|not))
        and (.[-1].data | .status=="failed" and .reason=="usage.invalid" and .exit_code==2
             and .artifacts==[] and .counts=={})' out >/dev/null
}
for entry in "$bin"/boombox-{config,convert,export,record,tracks,writesd}; do
    for lang in auto ja en xx; do
        common_failure "$entry" Unsupported --language "$lang" --dry-run
    done
    common_failure "$entry" --quiet --quiet --verbose --dry-run
    reject "$entry" --quiet --verbose --dry-run
    [[ ! -s out && $(cat err) == 'ERROR Unsupported or conflicting options. Check --help.' ]] || exit 1
done
common_failure "$cfg" Unsupported --set-language en
common_failure "$cfg" Unsupported --clear-language
[[ ! -e "$pkg/Resources/messages.en.json" ]] || exit 1
[[ $(find "$pkg/Resources/help" -name '*.txt' | wc -l) -eq 10 ]] || exit 1
for lang in ja en; do
    if [[ $lang == ja ]]; then export LC_ALL=ja_JP.UTF-8; else export LC_ALL=en_US.UTF-8; fi
    (
        export XDG_CONFIG_HOME="$work/artist-$lang"
        # Never capture the suggested account name in logs.
        printf 'artist\n\n' | "$cfg" >/dev/null
        printf 'artist\nNickname\nn\n' | "$cfg" >/dev/null
        [[ ! -e $XDG_CONFIG_HOME/boombox-tools/config.json ]] || exit 1
        printf 'artist\nNickname\ny\n' | "$cfg" >/dev/null
        "$cfg" --preferences | jq -e '.artist_configured and .playlist_album_artist=="Nickname"'
    )
    reject "$bin/boombox-tracks" --bogus
    grep -q ERROR err
    "$cfg" --show >"config-$lang"
    "$cfg" --events --list | jq -ec . >/dev/null
    for width in 32 110; do
        /usr/bin/script -q "tty.$lang.$width" /bin/bash -c 'stty cols "$1"; test -t 1 && "$2" --help' _ "$width" "$cfg" "$lang" </dev/null >/dev/null
        grep -q -- --preferences "tty.$lang.$width"
    done
    mkdir "$lang-dir"
    (
        cd "$lang-dir"
        run() { "$bin/boombox-convert" "$@"; }
        run >empty 2>empty.err
        [[ ! -s empty ]] || exit 1
        grep 'SUMMARY SAVED 0 / EXISTING 0' empty.err
        names='Check names' legacy='Old work/ remains' existing='Review existing audio in converted/'
        if grep -Fq "$legacy" empty.err; then exit 1; fi
        ffmpeg -v error -nostdin -f lavfi -i 'sine=duration=0.15' -c:a flac '1.flac'
        mkdir converted
        echo keep >converted/1.mp3
        cp 1.flac '2 日本 "語".flac'
        run --verbose --dry-run >pre 2>detail
        grep '^PENDING ' detail
        run >out 2>log
        [[ ! -s out && $(cat converted/1.mp3) == keep ]] || exit 1
        [[ $(grep -c '^INFO \[1/1\]' log) -ge 2 ]] || exit 1
        grep -Fx 'SUMMARY SAVED 1 / EXISTING 1 / EXCLUDED 0 / FAILED 0 / PENDING 0' log
        if grep -Eq $'\033|\r' log; then exit 1; fi
        run --quiet >out 2>quiet
        if grep -q '^INFO \[' quiet; then exit 1; fi
        grep '^SUMMARY ' quiet
        ffmpeg -v error -nostdin -i 'converted/2 日本 "語".mp3' -map 0:a -c copy -f hash -hash sha256 - >audio
        # Both names must be checked, even when only one output is new.
        cp 1.flac converted/1.flac
        run --format flac >out 2>names.log
        [[ ! -s out && $(grep -Fxc "INFO [2/2] $names" names.log) == 1 ]] || exit 1
        [[ $(grep -c '^INFO \[1/1\]' names.log) == 2 ]] || exit 1
        grep -Fx 'SUMMARY SAVED 1 / EXISTING 1 / EXCLUDED 0 / FAILED 0 / PENDING 0' names.log
        grep -Fq "$existing" names.log
        if grep -Fq "$legacy" names.log || grep -Eq $'\033|\r' names.log; then exit 1; fi
        mkdir WoRk
        /usr/bin/script -q tty.log /bin/bash -c 'test -t 2 && "$1" --format flac --dry-run' \
            _ "$bin/boombox-convert" "$lang" </dev/null >/dev/null
        [[ $(grep -Fc "INFO [2/2] $names" tty.log) == 1 && $(grep -Fc "$legacy" tty.log || :) == 0 ]] || exit 1
        "$bin/boombox-convert" --events --quiet --format flac --dry-run >events 2>diagnostics
        if grep -Fq "$names" diagnostics; then exit 1; fi
        jq -es '[.[] | select(.type=="progress" and .data.stage=="names") | [.data.completed,.data.total]]
                 == [[0,2],[2,2]] and .[-1].type=="result" and .[-1].data.exit_code==0' events >/dev/null
        # All excluded: the start and end of name checking coincide.
        mkdir excluded
        cp 'converted/2 日本 "語".mp3' excluded/only.mp3
        cd excluded
        "$bin/boombox-convert" --events --format flac --dry-run >events 2>diagnostics
        [[ $(grep -Fxc "INFO [0/0] $names" diagnostics) == 1 ]] || exit 1
        jq -es '[.[] | select(.type=="progress" and .data.stage=="names") | [.data.completed,.data.total]]
                 == [[0,0]] and .[-1].data.reason=="all_excluded"' events >/dev/null
        # Human diagnostics belong here, not in the integrity and profile checks.
        run --format flac --passthrough none 2>lossless.log
        grep -Fx 'EXCLUDED ./only.mp3 [convert.lossy_to_lossless] MP3 → FLAC' lossless.log
        head -c "$(( $(stat -f %z only.mp3) - 1 ))" only.mp3 > partial.mp3
        rc=0
        run --format aac 2>failure.log || rc=$?
        [[ $rc == 1 ]] || exit 1
        grep -Fx 'FAILED [audio.invalid] Decode or length check failed for ./partial.mp3' failure.log
        grep -Fx 'EXCLUDED ./only.mp3 [convert.mp3_to_aac] MP3 → AAC' failure.log
        grep -Fx 'SUMMARY SAVED 0 / EXISTING 0 / EXCLUDED 1 / FAILED 1 / PENDING 0' failure.log
    )
done
# The event for an unsuccessful encode is audio.conversion. The diagnostic
# additionally explains which playback limit the encoded file exceeded.
(
    mkdir bitrate
    cd bitrate
    ffmpeg -v error -nostdin -f lavfi -i anoisesrc=d=4:r=48000:a=0.1:seed=42 -ac 2 noise.flac
    rc=0
    "$bin/boombox-convert" --max-bitrate 32 2>failed || rc=$?
    [[ $rc == 1 ]] || exit 1
    grep -Fq '[audio.bitrate]' failed
    grep -Fx 'SUMMARY SAVED 0 / EXISTING 0 / EXCLUDED 0 / FAILED 1 / PENDING 0' failed
)
cmp config-en config-ja
cmp en-dir/audio ja-dir/audio
cp ja-dir/1.flac fixture/
for n in 1 2; do
    jq -n --argjson n "$n" '[{kind:"playlist",name:"Mix",id:"AB",tracks:[range(0;$n) | {id:"11",file:"1.flac",title:"日本 \"語\"\n{0}",seconds:0.15}]}]' >fixture/catalog.json
    for lang in en ja; do
        if [[ $lang == ja ]]; then export LC_ALL=ja_JP.UTF-8; else export LC_ALL=en_US.UTF-8; fi
        show() { "$bin/boombox-tracks" --self-test-catalog "$work/fixture" "$@" --playlist Mix; }
        show --format json | jq -Sec 'del(.run_id)' >"json-$lang"
        show --format tsv >"tsv-$lang"
        show >"list-$lang"
        "$bin/boombox-tracks" --verbose --self-test-catalog "$work/fixture" --playlist Mix >"detail-$lang" 2>"details-$lang"
        cmp "list-$lang" "detail-$lang"
        [[ $(grep -Fc '] ID 11 /' "details-$lang") == "$n" ]] || exit 1
        grep -Fq '{0}' "list-$lang"
    done
    cmp json-ja json-en
    cmp tsv-ja tsv-en
    cmp list-ja list-en
    if [[ $n == 1 ]]; then grep -Fq '1 track (' list-en; else grep -Fq '2 tracks (' list-en; fi
done
echo 'PASS English UI, stored settings, machine output, TTY, display modes and audio'
bash "$root/tests/test_presentation.sh"
# CLI integration: compare displayed exclusions with events and copied files.
bash "$root/tests/test_copy_only_exclusion.sh"

# Even if a retired option gets accepted, keep the trial away from real libraries.
mkdir rejected
cd rejected
export XDG_CONFIG_HOME="$PWD/settings"
old() {
    local entry=$bin/boombox-$1 plan events
    shift
    for plan in '' --dry-run; do
        for events in '' --events; do
            reject "$entry" $events $plan "$@" </dev/null
            if [[ -n $events ]]; then
                jq -es 'map(select(.type=="result"))|length==1 and
                    .[0].data.status=="failed" and .[0].data.exit_code==2 and .[0].data.artifacts==[]' out >/dev/null
            fi
            [[ ! -e settings && ! -e output && ! -e converted ]] || exit 1
        done
    done
}
for kind in export record; do
    old "$kind" --list
    old "$kind" --self-test-catalog "$work/fixture" --playlist Mix output
    old "$kind" --self-test-catalog "$work/fixture" --playlist-id AB output
    old "$kind" --self-test-catalog "$work/fixture" --output output --output output --playlist Mix
done
for arg in --blackhole --soundsource --direct --devices; do old record "$arg"; done
old record --direct --test
old record --device Demo
for kind in convert writesd; do
    for arg in --mp3 --aac --flac --alac; do old "$kind" "$arg"; done
    old "$kind" --format mp3 --format flac
done
for arg in --reverse -r -s; do old writesd "$arg"; done
old writesd --descending --shuffle
[[ -z $(find . ! -name . ! -name out ! -name err -print) ]] || exit 1
echo 'PASS rejected obsolete and conflicting arguments, including events'
