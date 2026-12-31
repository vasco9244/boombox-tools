# Synthetic regression helper for pre-existing verification and cache cases.
approvedWrite() {
    local bin=$1 flag="" rc=0 root
    shift
    root=$(mktemp -d "$PWD/add.XXXXXXXX")
    local args=()
    while (($#)); do
        case $1 in
            --format) [[ $2 == json ]] || return 2; shift;;
            --events) flag=events;;
            *) args+=("$1");;
        esac
        shift
    done
    bash "$here/folder-client.sh" "$bin" add "$root/live" "${args[@]}" || rc=$?
    cat "$root/live/${flag:-result}"
    return "$rc"
}
