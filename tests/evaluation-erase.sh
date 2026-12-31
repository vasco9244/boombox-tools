#!/bin/bash
# Synthetic Mix (three tracks). Use a fresh local log and fresh output parent.
set -euo pipefail
umask 077
b=$1 root=$2 dest=${3:-$2/output}
here=$(cd "$(dirname "$0")" && pwd -P)
[[ $root == /* && $dest == /* && ! -e $root && ! -L $root && ! -e $dest && ! -L $dest ]]
"$b" --capabilities | jq -e '.internal and .fixtures' >/dev/null
mkdir "$root"
mkdir "$dest"
if [[ $# == 4 ]]; then
    # Reuse a caller-supplied synthetic Mix and captured sidecar.
    : "${BOOMBOX_FIXTURE:?}"
    sample=$4
else
    mkdir "$root"/{home,config,cache,music}
    export HOME="$root/home" XDG_CONFIG_HOME="$root/config" XDG_CACHE_HOME="$root/cache" BOOMBOX_FIXTURE="$root/music"
    echo synthetic >"$root/music/library-id"
    ffmpeg -nostdin -v error -f lavfi -i sine=duration=2 -c:a flac "$root/music/a.flac"
    jq -n '[{kind:"playlist",id:"10",name:"Mix",tracks:[range(3)|{id:"a",file:"a.flac",title:"Tone",seconds:2}]}]' >"$root/music/catalog.json"
    "$b" config profile Player mp3 - album ascending --format json >"$root/profile"
    sample="$root/metadata.bin"
    printf '\x00\x05\x16\x07\x00\x02\x00\x00Mac OS X        \x00\x01\x00\x00\x00\x09\x00\x00\x00\x26\x00\x00\x00\x20%032d' 0 >"$sample"
fi
echo sibling >"$dest/guard"
cat >"$root/mutate" <<'HOOK'
#!/bin/bash
set -eu
p="$out/keep.pdf"
case $kind in
  data|magic) p="$out/._keep.pdf";;
  user) p="$out/._notes.pdf";;
esac
stat -f '%d:%i:%p:%z:%.9Fm' "$p" >"$1/before"
shasum -a 256 "$p" >"$1/pre.sha"
case $kind in
  ordinary|same|data|user|magic)
    offset=$(($(stat -f %z "$p")-1))
    if [[ $kind == magic ]];then offset=0;fi
    printf X | dd of="$p" conv=notrunc bs=1 seek=$offset 2>/dev/null
    if [[ $kind != ordinary ]];then touch -t 202601010100 "$p";fi
    stat -f '%d:%i:%p:%z:%.9Fm' "$p" >"$1/after"
    if [[ $kind != ordinary ]];then cmp "$1/before" "$1/after";fi
    shasum -a 256 "$p" >"$1/post.sha"
    ! cmp -s "$1/pre.sha" "$1/post.sha" || exit 1
    ;;
  both) echo New >"$p"; cat "$sample" >"$out/._extra";;
  demote) echo user >"$out/._keep.pdf";;
  create) cat "$sample" >"$out/._extra";;
  vanish) unlink "$out/._keep.pdf";;
  nested) cat "$sample" >"$out/sub/._note";touch -t 202606071100 "$out/sub";;
  mtime) touch -t 202606071100 "$out/sub";;
  add) echo extra >"$out/extra";;
  remove) unlink "$p";;
  exchange) mv "$p" "$out.saved"; echo new >"$p";;
  swap) mv "$out" "$out.saved";mkdir "$out";echo new >"$out/new";;
  link) mv "$p" "$out.saved";ln -s ../guard "$p";test -L "$p";;
  unreadable) chmod 000 "$p";;
esac
(cd "$out";find . -type f ! -perm -400 -print;find . -type f -perm -400 -exec shasum -a 256 {} +;find . -type l -exec readlink {} \;) | LC_ALL=C sort >"$1/expected"
HOOK
chmod 700 "$root/mutate"
export sample
bad=0
for phase in waiting staging;do
 for kind in both demote create vanish nested mtime same user data ordinary magic add remove exchange swap link unreadable control interrupt;do
    if [[ $phase == staging && ( $kind == interrupt || $kind == control ) ]];then continue;fi
    id=$phase-$kind
    export kind out="$dest/$id"
    mkdir "$out"
    log="$root/$id"
    if [[ $kind == nested || $kind == mtime ]];then mkdir "$out/sub";touch -t 202601010100 "$out/sub";fi
    printf '%%PDF-work-123' >"$out/keep.pdf"
    cat "$sample" >"$out/._keep.pdf"
    printf 'USER notes version 1' >"$out/._notes.pdf"
    touch -t 202601010100 "$out/keep.pdf" "$out/._keep.pdf" "$out/._notes.pdf"
    if [[ $dest == /Volumes/* && $kind == unreadable ]];then
      echo "$id unsupported on exFAT";continue
    fi
    unset BB_TEST_INTERRUPT_ERASE BB_AT_STAGE BB_BEFORE_REPLY
    if [[ $kind == interrupt ]];then export BB_TEST_INTERRUPT_ERASE=1;fi
    if [[ $phase == waiting ]];then export BB_BEFORE_REPLY="$root/mutate";else export BB_AT_STAGE="$root/mutate";fi
    rc=0
    bash "$here/folder-client.sh" "$b" empty "$log" Mix --output "$out" || rc=$?
    test -s "$log/expected"; test -s "$log/result"
    test "$(cat "$dest/guard")" == sibling
    (cd "$out";find . -type f ! -perm -400 -print;find . -type f -perm -400 -exec shasum -a 256 {} +;find . -type l -exec readlink {} \;) | LC_ALL=C sort >"$log/actual"
    pass=0
    case $kind in
    control|data|create|vanish|nested)
       count=1; dirs=0
       if [[ $kind == create || $kind == nested ]];then count=2;fi
       if [[ $kind == vanish ]];then count=0;fi
       if [[ $kind == nested ]];then dirs=1;fi
       [[ $rc == 0 ]] && jq -e --argjson n "$count" --argjson d "$dirs" '.verified==3 and .deleted==2+$d and (.managed_deleted_paths|length)==$n and .managed.AppleDouble==1 and (.deleted_paths|sort)==(.paths_to_remove|sort)' "$log/result" >/dev/null && pass=1;;
    interrupt) [[ $rc == 1 ]] && jq -e '.reason=="output.changed" and .deleted==1 and .written==0 and .verified==0 and .unconfirmed==3' "$log/result" >/dev/null && pass=1;;
    *) [[ $rc == 1 ]] && cmp -s "$log/expected" "$log/actual" && jq -e '.reason=="output.changed" and (.deleted//0)==0 and (.written//0)==0' "$log/result" >/dev/null && pass=1;;
    esac
    if [[ $pass == 1 && ( $kind == same || $kind == user ) ]];then
        "$b" write Mix --output "$out" --dry-run --format json >"$log/replan"
        jq -se '.[0].plan_id != .[1].plan_id and .[0].managed.AppleDouble==1 and .[1].managed.AppleDouble==1' "$log/result" "$log/replan" >/dev/null || pass=0
    fi
    jq -r --arg k "$id" --arg rc "$rc" --arg pass "$pass" '[$k,$rc,.reason//"-",.deleted//0,.written//0,.verified//0,$pass]|@tsv' "$log/result"
    if [[ $pass != 1 ]];then bad=$((bad+1));fi
    if [[ $kind == unreadable ]];then chmod 600 "$out/keep.pdf";fi
 done
done
echo "failures=$bad"
test "$bad" = 0
