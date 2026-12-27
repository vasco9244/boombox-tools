#!/bin/bash
# Real child processes and isolated media/settings, including interrupt races.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
bin=$(cd "${BOOMBOX_TEST_PACKAGE:-$root/build/dev-current}/bin" && pwd -P)
mkdir -p "$root/build/tests"
work=$(mktemp -d "$root/build/tests/event-review.XXXXXXXX")
out=${BOOMBOX_EVIDENCE:-$work}/review
mkdir "$out"
cd "$work"
trap 'chmod u+w readonly/converted 2>/dev/null || :; if [[ -n ${BOOMBOX_EVIDENCE:-} ]]; then rm -rf -- "$work"; fi' EXIT
export XDG_CONFIG_HOME="$work/xdg"
swiftc "$root/tests/stop_events.swift" -o stop
mkdir skip resume active large silent
ffmpeg -nostdin -v error -f lavfi -i 'sine=d=0.25:r=48000' -c:a alac tone.m4a
ffmpeg -nostdin -v error -f lavfi -i 'anullsrc=r=48000:cl=stereo' -t 0.25 -c:a pcm_f32le silent/source.caf
ffmpeg -nostdin -v error -f lavfi -i 'sine=d=0.25:r=48000' -ac 2 -c:a pcm_f32le active/source.caf
for dir in skip resume large; do cp tone.m4a "$dir/source.m4a"; done
for dir in skip resume active large silent; do
    jq -n --arg d "$dir" '[{id:"00000000000000AA",kind:"playlist",name:"Review",tracks:[
        range(1;(if $d=="large" then 5002 elif $d=="skip" then 202 elif $d=="resume" then 42 else 2 end)) as $n |
        {id:(("0000000000000000"+($n|tostring))[-16:]),title:"Track",seconds:0.25,
         protected:(if $d=="skip" then $n==201 elif $d=="resume" then ($n<3 or $n==41) else true end),
         file:(if $d=="active" or $d=="silent" then "source.caf" else "source.m4a" end)}]}]' > "$dir/catalog.json"
done
invoke() {
    local name=$1 cmd=$2 rc=0
    shift 2
    "$bin/boombox-$cmd" --events "$@" > "$out/$name.jsonl" 2>"$out/$name.stderr" || rc=$?
    echo "$rc" > "$out/$name.rc"
}
# A writable converted/ does not make the parent usable for staging.
mkdir -p workspace/converted fail-temp
ffmpeg -nostdin -v error -f lavfi -i 'sine=d=0.25:r=48000' -c:a aac workspace/input.m4a
(
    cd workspace
    saved_mode=$(/usr/bin/stat -f %Lp .)
    trap 'chmod "$saved_mode" .' EXIT
    shasum -a 256 input.m4a > "$out/workspace.sha256"
    chmod 555 .
    [[ ! -w . && -x . && -w converted ]] || exit 1
    invoke rootPreview convert --dry-run --format aac
    invoke rootRun convert --format aac
    shasum -a 256 -c "$out/workspace.sha256"
    [[ -z $(find . ! -name . ! -path ./converted ! -path ./input.m4a -print) ]] || exit 1
)
# Simulate a failed creation after the permission check, without filling a disk.
printf '#!/bin/bash\nexit 1\n' > fail-temp/mktemp
chmod +x fail-temp/mktemp
(
    cd workspace
    [[ -w . ]] || exit 1
    BOOMBOX_TOOLS_PATH="$work/fail-temp:$PATH" invoke tempFailed convert --format aac
    BOOMBOX_TOOLS_PATH="$work/fail-temp:$PATH" invoke previewTempFailed convert --dry-run --format aac
    shasum -a 256 -c "$out/workspace.sha256"
    [[ -z $(find . ! -name . ! -path ./converted ! -path ./input.m4a -print) ]] || exit 1
)
for entry in rootPreview rootRun tempFailed previewTempFailed; do
    case $entry in root*) why=workspace.permission ;; *) why=workspace.create ;; esac
    [[ $(cat "$out/$entry.rc") == 1 ]] || exit 1
    jq -es --arg why "$why" '
        [.[]|select(.type=="error")|.data.code]==[$why] and
        (.[-1].data|.status=="failed" and .reason==$why and .exit_code==1 and
          .counts=={} and .artifacts==[] and .summary.inputs==0)' "$out/$entry.jsonl" >/dev/null
done
# Even an inherited TMPDIR that points into converted/ must not cause a
# preview to make a probe there. Observe the actual staging path at creation.
mkdir watch-temp
cat > watch-temp/mktemp <<'END'
#!/bin/bash
set -eu
case "$2" in
    */.boombox-convert.*)
        parent=$(cd -P -- "${2%/*}" && pwd -P)
        case "$parent/" in "$PWD/"*) exit 91 ;; esac
        echo external > "$OBSERVED" ;;
esac
exec /usr/bin/mktemp "$@"
END
chmod +x watch-temp/mktemp
(
    cd workspace
    OBSERVED="$work/observed" BOOMBOX_TOOLS_PATH="$work/watch-temp:$PATH" TMPDIR="$PWD/converted" invoke nestedTemp convert --dry-run --format aac
    [[ $(cat "$out/nestedTemp.rc") == 0 && -s "$work/observed" ]] || exit 1
    [[ -z $(find . ! -name . ! -path ./converted ! -path ./input.m4a -print) ]] || exit 1
)
echo 'PASS workspace permissions and failed creation, input hash, no outputs or residue'
select_list() { selection=(--self-test-catalog "$work/$1" --playlist-id 00000000000000AA); }
# Create genuine v3 sessions with two verified files and a pending third song.
echo '{"start":0.2,"stop":0.25,"seconds":0.25}' > resume/playback-041.json
select_list resume
for sig in 2 15; do
    invoke "seed$sig" record "${selection[@]}" --output "seed$sig"
    jq -es '.[-1].data.counts.saved==2 and .[-1].data.status=="partial"' "$out/seed$sig.jsonl" >/dev/null
done
mv resume/playback-041.json saved-reply
for sig in 2 15; do
    select_list skip
    ./stop "$out/skip$sig" ' EXCLUDED ' "$sig" "$bin/boombox-record" --events "${selection[@]}" --output "discard$sig"
    ./stop "$out/resume$sig" ' VERIFIED ' "$sig" "$bin/boombox-record" --events --self-test-catalog "$work/resume" --resume "seed$sig"/record-session-*.json
    select_list active
    ./stop "$out/active$sig" ' START ' "$sig" "$bin/boombox-record" --events "${selection[@]}" --output "inflight$sig"
done
select_list large
for cmd in tracks record export; do
    opts=("${selection[@]}")
    if [[ $cmd != tracks ]]; then opts+=(--dry-run); fi
    invoke "$cmd" "$cmd" "${opts[@]}"
    for sig in 2 15; do
        ./stop "$out/$cmd$sig" details "$sig" "$bin/boombox-$cmd" --events "${opts[@]}"
    done
done
select_list silent
invoke silent record "${selection[@]}" --output quiet


ffmpeg -nostdin -v error -f lavfi -i 'sine=d=0.25:r=48000' -c:a aac input.m4a
mkdir -p mixed/converted excluded broken readonly/converted odd collision empty "$XDG_CONFIG_HOME/boombox-tools"
cp input.m4a mixed/a.m4a
cp input.m4a mixed/b.m4a
cp input.m4a mixed/converted/a.m4a
cp input.m4a excluded/a.m4a
cp input.m4a broken/a.m4a
printf invalid > broken/b.m4a
cp input.m4a readonly/a.m4a
cp input.m4a "odd/"$'x\xef\xbb\xbfy.m4a'
cp tone.m4a collision/a.m4a
ffmpeg -nostdin -v error -i tone.m4a collision/a.flac
(
    cd mixed
    invoke mixed convert --format aac
    cmp a.m4a converted/a.m4a
    cmp b.m4a converted/b.m4a
    invoke existing convert --format aac
)
(cd excluded; invoke excluded convert --format flac)
# A failure after inspection must leave both counters incomplete.
mkdir fail-bin runtime
cp input.m4a runtime/test.m4a
printf '#!/bin/bash\nexit 1\n' > fail-bin/ffmpeg
chmod +x fail-bin/ffmpeg
(
    cd runtime
    BOOMBOX_TOOLS_PATH="$work/fail-bin:$PATH" invoke runtime convert --format aac
    [[ ! -e converted/test.m4a ]]
    "$work/stop" "$out/convert15" "START " 15 "$bin/boombox-convert" --events --format aac
)
(cd broken; invoke broken convert --format aac)
(cd collision; invoke conflict convert --format mp3)
(cd odd; invoke name convert --format aac; cmp x*y.m4a converted/x*y.m4a)
(
    cd readonly
    chmod 555 converted
    [[ ! -w converted ]]
    invoke lockedPreview convert --dry-run --format aac
    invoke locked convert --format aac
    [[ ! -e converted/a.m4a ]]
    chmod 755 converted
    cp a.m4a converted/a.m4a
    chmod 555 converted
    invoke keepPreview convert --dry-run --format aac
    invoke keep convert --format aac
    cmp a.m4a converted/a.m4a
)
file="$XDG_CONFIG_HOME/boombox-tools/config.json"
echo '{"schema_version":1,"default_profile":"Music","profiles":{"Music":{"format":"mp3","bitrate":192},"Loud":{"format":"mp3","bitrate":320},"-s":{"format":"mp3"},"--Demo":{"format":"flac"}}}' > "$file"
cp "$file" saved.json
jq 'del(.profiles["--Demo"])' saved.json > "$file"
(cd empty
    invoke implicit config --resolve --max-bitrate 128
    invoke dash config --resolve --profile -s
    invoke aac-settings config --resolve --for convert --dry-run --format aac
    invoke aac-preview convert --dry-run --format aac
    for mode in standard explicit override; do
        case $mode in
            standard) opt=(--max-bitrate 128) ;;
            explicit) opt=(--profile Loud --max-bitrate 192) ;;
            override) opt=(--profile Music --max-bitrate 128 --bitrate 128) ;;
        esac
        invoke "resolve-$mode" config --resolve --for convert --dry-run "${opt[@]}"
        invoke "plan-$mode" convert --dry-run "${opt[@]}"
        invoke "write-$mode" config --resolve --for writesd --dry-run "${opt[@]}"
        "$bin/../libexec/boombox-config" resolve writesd --dry-run "${opt[@]}" > "$out/$mode.json"
    done
    [[ ! -e converted ]]
)
cp saved.json "$file"
invoke legacy config --resolve --profile --Demo
invoke legacyList config --list
invoke legacyShow config --show --Demo
cmp saved.json "$file"
jq 'del(.profiles["--Demo"])' saved.json > "$file"
cp "$file" original.json
invoke unsafe config --validate --Demo '{"format":"flac"}'
invoke allowed config --validate -Demo '{"format":"flac"}'
cmp "$file" original.json
if "$bin/boombox-config" --new --Demo </dev/null > new.log 2>&1; then exit 1; fi
grep -q 'config.name' new.log
echo '{"schema_version":1,"default_profile":"","profiles":{"--Demo":{"format":"aac"}}}' > unsafe.json
if "$bin/boombox-config" --import unsafe.json > import.log 2>&1; then exit 1; fi
grep -q 'config.name' import.log
cmp "$file" original.json
printf '\357\273\277' > bom.jsonl
cat "$out/name.jsonl" >> bom.jsonl
cp "$out/name.rc" bom.rc
if /usr/bin/osascript -l JavaScript "$root/tests/event_client.js" "$root" "$work" --file bom > bom.log 2>&1; then exit 1; fi
grep -q 'leading BOM' bom.log
/usr/bin/osascript -l JavaScript "$root/tests/event_client.js" "$root" "$out" --review
echo "PASS profile name guards, read-only inputs and destinations, no settings mutations"
