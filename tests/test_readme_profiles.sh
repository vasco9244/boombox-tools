#!/bin/bash
# Interpret only the documented arguments with the settings resolver. Never invoke a writer.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
cfg=${BOOMBOX_TEST_PACKAGE:?}/bin/boombox-config
work=$(mktemp -d "${TMPDIR:-/tmp}/readme-profiles.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
export HOME="$work/home" XDG_CONFIG_HOME="$work/config"
mkdir -p "$HOME" "$XDG_CONFIG_HOME/boombox-tools"
cd "$work"
cat > "$XDG_CONFIG_HOME/boombox-tools/config.json" <<'EOF'
{"schema_version":1,"default_profile":"HiRes","profiles":{
 "HiRes":{"format":"flac","volume":"MUSIC","max_sample_rate":96000,"max_bit_depth":24,"passthrough":["aac","mp3"]},
 "Car":{"format":"mp3","volume":"CAR","bitrate":192,"max_bitrate":192,"max_sample_rate":48000,"channels":"stereo"},
 "Stereo":{"format":"aac","volume":"STEREO"}}}
EOF
resolve() {
    "$cfg" --events --resolve --for "$@" | jq -eSc 'select(.type=="settings") | .data.resolved'
}
for doc in "$root/README.md" "$root/README.ja.md"; do
    awk -F'`' '/^\| .*boombox-writesd / {print $2 "|" $4}' "$doc" > rows
    : > seen
    while IFS='|' read -r preview write; do
        [[ "$preview" == "$write --dry-run" ]]
        read -r cmd flag profile order rest <<<"$write"
        [[ "$cmd" == boombox-writesd && "$flag" == --profile && -z "$rest" ]]
        case "$profile" in
            Car) other=HiRes; volume=CAR; format=mp3 ;;
            HiRes) other=Car; volume=MUSIC; format=flac ;;
            Stereo) other=Car; volume=STEREO; format=aac ;;
            *) exit 1 ;;
        esac
        "$cfg" --use "$other" >/dev/null
        grep -Fq "boombox-convert --profile $profile" "$doc"
        grep -Fq "boombox-convert --profile $profile --dry-run" "$doc"
        resolve convert --profile "$profile" --dry-run > convert-plan
        resolve convert --profile "$profile" > convert
        jq -Sc 'del(.dry_run)' convert-plan > expected
        jq -Sc 'del(.dry_run)' convert | cmp - expected
        case "$profile" in
            Car) jq -e '.max_bitrate==192 and .bitrate==192 and .max_sample_rate==48000 and .channels=="stereo"' convert ;;
            Stereo) jq -e '.max_bitrate==null and .format=="aac"' convert ;;
            HiRes) jq -e '.max_bit_depth==24 and .max_sample_rate==96000 and (.passthrough|sort)==["aac","mp3"]' convert ;;
        esac >/dev/null
        resolve writesd --profile "$profile" "$order" --dry-run > preview
        resolve writesd --profile "$profile" "$order" > actual
        jq -e --arg v "$volume" --arg f "$format" --arg p "$profile" --arg o "${order#--}" '
          .profile==$p and .volume==$v and .format==$f and .order==$o and .dry_run==false and .layout==(if $o=="shuffle" then "flat" else "preserve" end)' actual >/dev/null
        jq -e '.dry_run==true' preview >/dev/null
        jq -Sc 'del(.dry_run)' preview > expected
        jq -Sc 'del(.dry_run)' actual | cmp - expected
        jq -Sc 'del(.dry_run,.order,.layout)' convert > expected
        jq -Sc 'del(.dry_run,.order,.layout)' actual | cmp - expected
        echo "$profile $order" >> seen
    done < rows
    printf '%s\n' 'Car --ascending' 'Car --descending' 'Car --shuffle' 'HiRes --ascending' 'Stereo --ascending' | cmp - seen
done
echo 'PASS device, format, limits and order in both README files'
