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
reject() { local r=0; "$@" >out 2>err || r=$?; [[ $r == 2 ]]; }
cfg=$bin/boombox-config
export LC_MESSAGES=ja_JP.UTF-8 LANG=en_US.UTF-8
unset LC_ALL
jq -e '
  def args: [scan("\\{[0-9]+\\}|%[0-9.]*[fds]")]|sort;
  length>0 and (to_entries|all(.value!="" and (.value|args)==(.key|args)))' "$pkg/Resources/messages.en.json"
jq -e 'all(.[]; test("[ぁ-んァ-ヶ一-龯]")|not)' "$pkg/Resources/messages.en.json"
for entry in "$bin"/*; do
    for lang in en ja; do
        "$entry" --language "$lang" --help >"$lang"
        grep -Fq -- --language "$lang"
        grep -Fq -- --quiet "$lang"
        grep -Fq -- "${entry##*/}" "$lang"
        "$entry" --language "$lang" --capabilities >"caps-$lang"
    done
    cmp caps-en caps-ja
    grep -Fq Example: en
    grep -Fq 例: ja
    jq -Rse 'test("[ぁ-んァ-ヶ一-龯]")|not' en >/dev/null
done
"$cfg" --language en --help > english
"$cfg" --language ja --help > japanese
"$cfg" --help | cmp - japanese
LC_ALL=en_US.UTF-8 "$cfg" --help | cmp - english
LC_ALL=C "$cfg" --help | cmp - japanese
LC_ALL=fr_FR.UTF-8 "$cfg" --help | cmp - japanese
"$cfg" --set-language en
"$cfg" --help | cmp - english
"$cfg" --language auto --help | cmp - japanese
"$cfg" --language ja --help | cmp - japanese
"$cfg" --preferences | jq -e '.language=="en"'
"$cfg" --set-language ja
"$cfg" --help | cmp - japanese
"$cfg" --clear-language
reject "$cfg" --language xx
reject "$cfg" --verbose --quiet --help
# A missing translation falls back to Japanese without hiding the failure.
cp -Rp "$pkg" limited
mv limited/Resources/messages.en.json messages-en
mv limited/Resources/help/boombox-convert.en.txt convert-en
limited/bin/boombox-convert --language en --help | cmp - "$pkg/Resources/help/boombox-convert.txt"
code=0
limited/bin/boombox-config --language en --bogus >out 2>err || code=$?
[[ $code == 1 && ! -s out ]]
grep -Fq '操作と名前を確認してください' err
for lang in ja en; do
    (
        export XDG_CONFIG_HOME="$work/artist-$lang"
        # Never capture the suggested account name in logs.
        printf 'artist\n\n' | "$cfg" --language "$lang" >/dev/null
        printf 'artist\nNickname\nn\n' | "$cfg" --language "$lang" >/dev/null
        [[ ! -e $XDG_CONFIG_HOME/boombox-tools/config.json ]]
        printf 'artist\nNickname\ny\n' | "$cfg" --language "$lang" >/dev/null
        "$cfg" --preferences | jq -e '.artist_configured and .playlist_album_artist=="Nickname"'
    )
    reject "$bin/boombox-tracks" --language "$lang" --bogus
    grep -q ERROR err
    "$cfg" --language "$lang" --show >"config-$lang"
    "$cfg" --events --language "$lang" --list | jq -ec . >/dev/null
    "$cfg" --language "$lang" --events --list | jq -ec . >/dev/null
    for width in 32 110; do
        /usr/bin/script -q "tty.$lang.$width" /bin/bash -c 'stty cols "$1"; test -t 1 && "$2" --language "$3" --help' _ "$width" "$cfg" "$lang" </dev/null >/dev/null
        grep -q -- --language "tty.$lang.$width"
    done
    mkdir "$lang-dir"
    (
        cd "$lang-dir"
        run() { "$bin/boombox-convert" --language "$lang" "$@"; }
        run >empty 2>empty.err
        [[ ! -s empty ]]
        grep 'SUMMARY 0' empty.err
        ffmpeg -v error -nostdin -f lavfi -i 'sine=duration=0.15' -c:a flac '1.flac'
        mkdir converted
        echo keep >converted/1.mp3
        cp 1.flac '2 日本 "語".flac'
        run --verbose --dry-run >pre 2>detail
        grep '^PLAN ' detail
        run >out 2>log
        [[ ! -s out && $(cat converted/1.mp3) == keep ]]
        [[ $(grep -c '^INFO \[1/1\]' log) -ge 2 ]]
        grep '^SUMMARY .*1.*1.*0' log
        if grep -Eq $'\033|\r' log; then exit 1; fi
        run --quiet >out 2>quiet
        if grep -q '^INFO \[' quiet; then exit 1; fi
        grep '^SUMMARY ' quiet
        ffmpeg -v error -nostdin -i 'converted/2 日本 "語".mp3' -map 0:a -c copy -f hash -hash sha256 - >audio
    )
done
cmp config-en config-ja
cmp en-dir/audio ja-dir/audio
cp ja-dir/1.flac fixture/
for n in 1 2; do
    jq -n --argjson n "$n" '[{kind:"playlist",name:"Mix",id:"AB",tracks:[range(0;$n) | {id:"11",file:"1.flac",title:"日本 \"語\"\n{0}",seconds:0.15}]}]' >fixture/catalog.json
    for lang in en ja; do
        show() { "$bin/boombox-tracks" --language "$lang" --self-test-catalog "$work/fixture" "$@" --playlist Mix; }
        show --format json | jq -Sec 'del(.run_id)' >"json-$lang"
        show --format tsv >"tsv-$lang"
        show >"list-$lang"
        "$bin/boombox-tracks" --language "$lang" --verbose --self-test-catalog "$work/fixture" --playlist Mix >"detail-$lang" 2>"details-$lang"
        cmp "list-$lang" "detail-$lang"
        [[ $(grep -Fc '] ID 11 /' "details-$lang") == "$n" ]]
        grep -Fq '{0}' "list-$lang"
    done
    cmp json-ja json-en
    cmp tsv-ja tsv-en
    grep -q "全${n}曲" list-ja
    if [[ $n == 1 ]]; then grep -Fq '1 track (' list-en; else grep -Fq '2 tracks (' list-en; fi
done
echo 'PASS locale, override, stored settings, machine output, TTY, display modes and audio'
