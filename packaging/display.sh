bb_text() { printf '%s' "$1"; }
bb_print() { printf "$@"; }
bb_mode=${BOOMBOX_DETAIL:-normal}
bb_verbose() { [[ $bb_mode == verbose ]]; }
bb_detail() { bb_verbose || [[ $bb_mode != quiet && $1 -lt 5 ]]; }
bb_settings() {
    local phase=Run name format
    if /usr/bin/jq -e .dry_run <<< "$1" >/dev/null; then phase=Preview; fi
    name=$(/usr/bin/jq -r '.profile // empty' <<< "$1")
    format=$(/usr/bin/jq -r 'if .copy_only then "copy-only (MP3, AAC, ALAC, FLAC within device limits)" else .format end' <<< "$1")
    [[ -n $name ]] || name=Built-in
    bb_print 'INFO %s / profile %s / format %s\n' "$phase" "$name" "$format"
    if bb_verbose; then
        /usr/bin/jq -r 'to_entries[] | select(.value != null) | "INFO \(.key) = \(.value|tojson)"' <<< "$1" >&2
    fi
}
bb_progress() {
    local bb_format
    [[ $bb_mode != quiet ]] || return 0
    if ! bb_verbose && (( $2 > 1 && $2 % 10 != 0 )) && [[ $2 != "$3" ]]; then return 0; fi
    case $1 in
        inspect) bb_format='Inspect' ;;
        verify) bb_format='Verify' ;;
        names) bb_format='Check names' ;;
        copy) bb_format='Copy' ;;
        convert) bb_format='Encode or copy' ;;
    esac
    printf 'INFO [%s/%s] %s\n' "$2" "$3" "$bb_format"
}
bb_keys=() bb_counts=() bb_categories=0
bb_exclude() {
    local i key="$1 $2"
    for ((i=0; i<bb_categories; i++)); do
        if [[ ${bb_keys[i]} == "$key" ]]; then bb_counts[i]=$((bb_counts[i]+1)); return; fi
    done
    bb_keys[bb_categories]=$key
    bb_counts[bb_categories]=1
    bb_categories=$((bb_categories+1))
}
bb_breakdown() {
    local i key bb_format
    for ((i=0; i<bb_categories; i++)); do
        key=${bb_keys[i]}
        case ${key%% *} in
            audio.format) bb_format='format' ;;
            audio.bitrate) bb_format='bitrate over limit or unknown' ;;
            audio.downmix|audio.channels) bb_format='channels' ;;
            audio.rate) bb_format='sample rate limit' ;;
            audio.depth) bb_format='bit depth limit' ;;
            convert.lossy_to_lossless) bb_format='lossy to lossless' ;;
            convert.mp3_to_aac) bb_format='MP3 to AAC' ;;
            *) bb_format='incompatible' ;;
        esac
        printf 'INFO [%s] %s × %d (%s)\n' "${key%% *}" "${key#* }" "${bb_counts[i]}" "$bb_format"
    done
}
bb_interrupted() {
    if (( erase_started )); then
        bb_print 'WARN Removed %d / copies verified %d. Inspect the medium.\n' "$deleted" "$copied" >&2
    fi
}
bb_summary() {
    printf 'SUMMARY SAVED %d / EXISTING %d / EXCLUDED %d / FAILED %d / PENDING %d' "$1" "$2" "$3" "$4" "$5"
    if (( ${6:-0} )); then printf ' / INTERRUPTED %d' "$6"; fi
    printf '\n'
}
