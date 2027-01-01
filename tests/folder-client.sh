#!/bin/bash
# Synthetic client only. Reply on the same pipe, with that request's IDs.
set -euo pipefail
umask 077
b=$1 answers=$2 log=$3
shift 3
[[ $b == /* && $log == /* && ! -e $log && -n ${BOOMBOX_FIXTURE:-} ]]
"$b" --capabilities | jq -e '.fixtures and .internal and .version=="1.9.1-dev"' >/dev/null
mkdir "$log"
if [[ -n ${BB_AT_VALIDATE:-} ]];then export BB_TEST_VALIDATED_INPUT="$log/continue";fi
mkfifo "$log/in" "$log/out"
"$b" write "$@" --events --approval-events <"$log/in" >"$log/out" 2>"$log/err" &
pid=$!
trap 'kill "$pid" 2>/dev/null || :' EXIT
exec 3>"$log/in"
while IFS= read -r line; do
    printf '%s\n' "$line" >> "$log/events"
    case $line in
      *'"stage":"validate"'*) if [[ -n ${BB_AT_VALIDATE:-} ]];then "$BB_AT_VALIDATE" "$log";touch "$log/continue";unset BB_AT_VALIDATE;fi;;
      *'"stage":"stage"'*) if [[ -n ${BB_AT_STAGE:-} ]];then "$BB_AT_STAGE" "$log";unset BB_AT_STAGE;fi;;
      *'"type":"approval"'*)
        answer=${answers%%,*}
        if [[ $answer == eof ]];then exec 3>&-; continue;fi
        if [[ $answers == *,* ]];then answers=${answers#*,};else answers=cancel;fi
        if [[ -n ${BB_BEFORE_REPLY:-} ]];then "$BB_BEFORE_REPLY" "$log"; unset BB_BEFORE_REPLY; fi
        jq -c --arg a "$answer" '{run_id,request_id,kind,answer:$a}' <<<"$line" >&3
        ;;
    esac
done <"$log/out"
exec 3>&-
rc=0
wait "$pid" || rc=$?
trap - EXIT
unlink "$log/in"; unlink "$log/out"
echo "$rc" > "$log/exit"
jq -se 'map(.sequence)==[range(1;length+1)] and (map(.run_id)|unique|length)==1 and (map(select(.type=="result"))|length)==1 and .[-1].type=="result"' "$log/events" >/dev/null
tail -1 "$log/events" > "$log/result"
exit "$rc"
