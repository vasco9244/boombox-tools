#!/bin/bash
set -euo pipefail
umask 077
here=$(cd "$(dirname "$0")" && pwd -P)
b=$1
out=$2
[[ $b == /* && $out == /* && ! -e $out && ! -L $out ]]
"$b" --capabilities | jq -e '.internal and .fixtures and .version=="1.9.0-dev"' >/dev/null
mkdir "$out"
cd "$out"
sandbox() {
    export HOME=$PWD/home BOOMBOX_FIXTURE=$PWD/lib XDG_CONFIG_HOME=$PWD/config XDG_CACHE_HOME=$PWD/cache
    mkdir home lib
    echo sandbox >lib/library-id
    echo '[]' >lib/catalog.json
}
sandbox
mkdir -p config/boombox-tools
f=config/boombox-tools/config.json
generate() {
    jq -nc --argjson n "$1" '{schema_version:1,default_profile:"",profiles:(reduce range($n) as $i ({};.["P"+($i|tostring)+("z"*228)]={format:"mp3"}))}'
}
generate 4000 >oversize
generate 3700 >fits
[[ $(wc -c <oversize) -lt 1048576 ]]
fail=0
for command in migrate export import set; do
    cp oversize "$f"
    case "$command" in
        migrate) set -- migrate ;;
        export) set -- export public.json ;;
        import) cp fits "$f"; set -- import oversize ;;
        set) set -- set playlist_album_artist DJ ;;
    esac
    cp "$f" "$command.before"
    rc=0
    "$b" config "$@" --format json >"$command.json" || rc=$?
    echo "$rc" >"$command.rc"
    cp "$f" "$command.after"
    if [[ $rc == 2 && ! -e public.json ]] && cmp -s "$command.before" "$f" &&
       jq -e '.status=="failed" and (.message | contains("1 MiB"))' "$command.json" >/dev/null; then
        echo "PASS $command"
    else echo "FAIL $command"; fail=1; fi
done
cp fits "$f"
"$b" config migrate --format json >valid.json
jq -e '.schema_version==2 and (.profiles|length)==3700' "$f" >/dev/null
"$b" config export checked.json --format json >exported.json
cmp checked.json "$f"
"$b" config migrate --format json >retry.json
cmp checked.json "$f"
echo 'PASS within limit'
exit "$fail"
