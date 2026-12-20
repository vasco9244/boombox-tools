#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
mkdir -p "$root/build/tests"
work="$(mktemp -d "$root/build/tests/native-io.XXXXXXXX")"
pids=()
cleanup() {
    for pid in "${pids[@]:-}"; do [[ -z "$pid" ]] || kill -TERM "$pid" 2>/dev/null || true; done
    for pid in "${pids[@]:-}"; do [[ -z "$pid" ]] || kill -KILL "$pid" 2>/dev/null || true; done
    for pid in "${pids[@]:-}"; do [[ -z "$pid" ]] || wait "$pid" 2>/dev/null || true; done
    rm -rf -- "$work"
}
trap cleanup EXIT
swiftc -swift-version 5 -O "$root/tests/supervisor.swift" -o "$work/native-io"
h="$work/native-io"
reject() { if "$@"; then printf 'FAIL expected error: %s\n' "$*" >&2; exit 1; fi; }
wait_file() {
    local i
    for ((i=0;i<200;i++)); do [[ -e "$1" ]] && return; sleep .05; done
    printf 'FAIL timeout: %s\n' "$1" >&2; exit 1
}
wait_gone() {
    local i
    for ((i=0;i<200;i++)); do kill -0 "$1" 2>/dev/null || return 0; sleep .05; done
    printf 'FAIL process remained alive: %s\n' "$1" >&2; exit 1
}
wait_content() {
    local i
    for ((i=0;i<200;i++)); do [[ -s "$1" ]] && return; sleep .05; done
    printf 'FAIL no content: %s\n' "$1" >&2; exit 1
}
export MARKER="$work/done"
body='if [[ ! -f "$MARKER" ]]; then sleep .3; printf built >> "$MARKER"; fi'
"$h" lock "$work/lock" /bin/bash -c "$body" & a=$!; pids+=("$a")
"$h" lock "$work/lock" /bin/bash -c "$body" & b=$!; pids+=("$b")
wait "$a"; wait "$b"; pids=()
[[ "$(cat "$MARKER")" == built ]]
printf 'PASS concurrent build lock\n'
export BOOMBOX_TEST_ENV=$'日本語 = spaces\nsecond line'
"$h" lock "$work/lock" /bin/bash -c '[[ "$BOOMBOX_TEST_ENV" == $'"'"'日本語 = spaces\nsecond line'"'"' ]]'
printf 'PASS inherited environment (Unicode, spaces, equals, newline)\n'
export READY="$work/ready" FINISH="$work/finish"
"$h" lock "$work/lock" /bin/bash -c 'touch "$READY"; sleep .6; touch "$FINISH"' & p=$!; pids+=("$p")
wait_file "$READY"
kill -KILL "$p"; wait "$p" 2>/dev/null || true; pids=()
"$h" lock "$work/lock" /bin/bash -c 'test -e "$FINISH"'
printf 'PASS inherited lock after parent death\n'
rm "$READY"
"$h" lock "$work/lock" /bin/bash -c 'touch "$READY"; sleep 30' & p=$!; pids+=("$p")
wait_file "$READY"; kill -TERM "$p"; code=0; wait "$p" || code=$?
[[ "$code" == 143 ]]; pids=()
"$h" lock "$work/lock" /bin/bash -c 'exit 0'
printf 'PASS signal forwarding and lock release\n'

printf music > "$work/source"
ln -s "$work/source" "$work/lock-link"
reject "$h" lock "$work/lock-link" /usr/bin/true
[[ -L "$work/lock-link" && "$(cat "$work/source")" == music ]] || exit 1
mkfifo "$work/lock-fifo"
reject "$h" lock "$work/lock-fifo" /usr/bin/true
printf 'PASS invalid lock file rejection\n'

rm "$READY"
"$h" lock "$work/lock" /bin/bash -c 'touch "$READY"; exec /bin/sleep 30' & owner=$!; pids+=("$owner")
wait_file "$READY"
code=0
"$h" lock --timeout .2 "$work/lock" /usr/bin/true || code=$?
[[ "$code" == 124 ]]; kill -0 "$owner"
"$h" lock "$work/lock" /usr/bin/true 2> "$work/waiter.log" & waiter=$!; pids+=("$waiter")
wait_content "$work/waiter.log"
kill -TERM "$waiter"; code=0; wait "$waiter" || code=$?
[[ "$code" == 143 ]]; kill -0 "$owner"
kill -TERM "$owner"; code=0; wait "$owner" || code=$?
[[ "$code" == 143 ]]; pids=()
"$h" lock --timeout .2 "$work/lock" /usr/bin/true
printf 'PASS bounded lock wait and waiter cancellation without owner disruption\n'

code=0
"$h" run 0.2 /bin/sleep 30 || code=$?
[[ "$code" == 124 ]]
"$h" run 2 /bin/bash -c 'exit 7' || code=$?
[[ "$code" == 7 ]]
printf 'PASS suite timeout and child exit status\n'

# The outer shell exits on TERM, while the nested lock supervisor must get time
# to kill its own, separately grouped child that ignores TERM.
export NATIVE_HELPER="$h" NESTED_LOCK="$work/nested.lock" NESTED_CHILD="$work/nested-child" NESTED_STARTED="$work/nested-started"
cat > "$work/nested.sh" <<'SH'
#!/bin/bash
"$NATIVE_HELPER" lock "$NESTED_LOCK" /bin/bash -c 'trap "" TERM; echo $$ > "$NESTED_CHILD"; exec /bin/sleep 30' &
wait
SH
code=0
"$h" run 1 /bin/bash "$work/nested.sh" || code=$?
[[ "$code" == 124 ]]
wait_content "$NESTED_CHILD"
child="$(cat "$NESTED_CHILD")"; pids+=("$child")
wait_gone "$child"; pids=()
"$h" lock --timeout .2 "$NESTED_LOCK" /usr/bin/true
printf 'PASS nested supervisor timeout, descendant cleanup and lock release\n'

# A successful shell may leave background work behind; supervision owns that group.
export BACKGROUND_PID="$work/background.pid"
"$h" run 2 /bin/bash -c '/bin/sleep 30 & echo $! > "$BACKGROUND_PID"; exit 0'
child="$(cat "$BACKGROUND_PID")"; pids+=("$child")
wait_gone "$child"; pids=()
printf 'PASS background descendant cleanup after direct child exit\n'
