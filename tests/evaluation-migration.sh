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
fail=0
test_one() {
    local key=$1 expected=$2 rc=0
    cp "$f" "$key.before"
    "$b" config migrate --format json >"$key.json" 2>"$key.err" || rc=$?
    cp "$f" "$key.after"
    echo "$rc" >"$key.rc"
    if [[ "$rc" != "$expected" ]] || { [[ $expected != 0 ]] && ! cmp -s "$key.before" "$f"; }; then
        echo "FAIL $key rc=$rc"; fail=1; return
    fi
    if [[ $expected != 0 ]]; then
        jq -e '.status=="failed" and ((.message//.detail//.error//.reason)|length>0)' "$key.json" >/dev/null
    else
        jq -e '.status=="ok"' "$key.json" >/dev/null
        jq -e '.schema_version==2' "$f" >/dev/null
    fi
    echo "PASS $key"
}
while read -r name value; do
    jq -n --argjson p "$value" '{schema_version:1,default_profile:"P",profiles:{P:({format:"mp3",volume:"CARD",order:"ascending"}+$p)}}' >"$f"
    test_one "$name" 2
done <<'BAD'
formats {"formats":42}
copy-bitrate {"copy_only":true,"bitrate":128}
cap {"bitrate":320,"max_bitrate":128}
preferred {"preferred":"alac"}
channels-v2 {"max_channels":6,"channels":"stereo"}
limits {"limits":{}}
review {"needs_review":true}
bogus {"x":false}
type {"format":null}
order {"order":true}
bad-order {"order":"random"}
layout {"layout":"flat"}
shuffle {"order":"shuffle"}
shuffle-layout {"order":"shuffle","layout":"preserve"}
copy-number {"copy_only":1}
copy-null {"copy_only":null}
copy-quality {"copy_only":true,"quality":"V0"}
copy-stereo {"copy_only":true,"channels":"stereo"}
quality {"quality":"V1"}
quality-codec {"format":"flac","quality":"V0"}
quality-rate {"quality":"V0","bitrate":128}
rate-codec {"format":"aac","bitrate":128}
aac-cap {"format":"aac","max_bitrate":255}
bitrate {"bitrate":81}
rate-type {"bitrate":"128"}
limit-type {"max_bitrate":true}
limit-low {"max_bitrate":7}
limit-high {"max_bitrate":10000}
sample {"max_sample_rate":384001}
depth {"max_bit_depth":12}
pass-type {"passthrough":"flac"}
pass-duplicate {"passthrough":["flac","flac"]}
pass-format {"passthrough":["x"]}
channels {"channels":"surround"}
uuid {"volume_uuid":false}
disk {"disk_uuid":"00000000-0000-0000-0000-000000000001"}
label {"volume":".."}
BAD
echo '{"schema_version":1,"default_profile":"P","profiles":{"P":{"format":"mp3"},"Q":{"format":"mp3","bitrate":160,"max_bitrate":96}}}' >"$f"
test_one secondary 2
echo '{"schema_version":1,"default_profile":"P","profiles":{"P":{"format":"mp3","passthrough":["flac"],"bitrate":192,"max_bitrate":192,"channels":"stereo","layout":"flat","order":"shuffle"},"Q":{"format":"aac","copy_only":true,"max_bitrate":128,"channels":"exclude"}}}' >"$f"
chmod 500 config/boombox-tools
test_one locked 1
chmod 700 config/boombox-tools
test_one valid 0
jq -e '.default_profile=="P" and (.profiles.P | .formats==["mp3","flac"] and .preferred=="mp3" and .max_bitrate==192 and .bitrate==192 and .max_channels==2 and .order=="shuffle" and .layout=="flat") and .profiles.Q.needs_review==true' "$f" >/dev/null
test_one again 0
cmp again.before again.after
exit "$fail"
