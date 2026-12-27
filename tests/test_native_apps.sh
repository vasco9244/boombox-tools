#!/bin/bash
set -euo pipefail
work=$(mktemp -d "${TMPDIR:-/tmp}/native-tests.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
export HOME="$work/home" XDG_CONFIG_HOME="$work/config"
mkdir -p "$HOME" "$XDG_CONFIG_HOME"
for locale in en_US.UTF-8 ja_JP.UTF-8; do
    export LC_ALL="$locale"
    for kind in export record tracks; do
        "$BOOMBOX_TEST_PACKAGE/bin/boombox-$kind" --self-test </dev/null | tee "$work/$kind.log"
        if [[ $kind == record ]]; then
            [[ $(grep -c '^TEST direct timeline ' "$work/record.log") == 7 ]]
            [[ $(grep -c 'gap=3439 expected=4051 actual=7490' "$work/record.log") == 2 ]]
            reasons=('process unavailable' 'control denied' 'timed out')
            codes=(-600 -1743 -1712)
            for i in 0 1 2; do
                grep -F "TEST Music OSStatus ${codes[i]} " "$work/record.log" | grep -Fq "${reasons[i]}"
            done
            for scenario in prepare restore record cancel; do
                grep -F "TEST issue $scenario " "$work/record.log" >"$work/issues"
                labels=('volume (pVol)'); repeat='repeat (pRpt)'; reason='Settings restoration failed'
                if [[ $scenario != prepare ]]; then labels+=("$repeat"); fi
                if [[ $scenario == restore ]]; then
                    labels+=('Stop refused')
                    grep -Fq "TEST recovery restore $reason" "$work/record.log"
                fi
                for label in "${labels[@]}"; do grep -Fq "$label" "$work/issues"; done
            done
        fi
        echo "PASS native self-test $locale $kind"
    done
    code=0
    "$BOOMBOX_TEST_PACKAGE/bin/boombox-record" --resume "$work/missing-session" >"$work/out" 2>"$work/err" || code=$?
    [[ $code == 1 ]]
    grep -Fq 'Cannot read session. Check the JSON file.' "$work/err"
    if grep -Eq '初回の|[Ff]irst run' "$work/err"; then exit 1; fi
done
