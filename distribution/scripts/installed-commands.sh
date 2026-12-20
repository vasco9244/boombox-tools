#!/bin/bash
# Source this file from the builder and from the isolated receiver tests.
commands=(boombox-{tracks,export,record,import-file,import-ytdlp,info,orphans,convert,writesd,config})

check_installed_commands() (
    set -euo pipefail
    local prefix=$1 keg=$2 version=$3 commit=$4 cmd executable result
    if [[ $version == 1.0.1 ]]; then commands=("${commands[@]:0:9}"); fi
    [[ $commit =~ ^[0-9a-f]{40}$ && $keg == "$prefix/Cellar/boombox-tools/$version" ]] || exit 1
    jq -e --arg version "$version" '
        .source.versions | .stable==$version and ((has("version_scheme") | not) or .version_scheme==0)
    ' "$keg/INSTALL_RECEIPT.json" >/dev/null || exit 1
    jq -e --arg version "$version" --arg commit "$commit" '
        .product=="boombox-tools" and .version==$version and .commit==$commit and .dirty==false
    ' "$keg/libexec/manifest.json" >/dev/null || exit 1
    shopt -s nullglob dotglob
    local entries=("$keg"/bin/*)
    [[ ${#entries[@]} == ${#commands[@]} ]] || exit 1
    for cmd in "${commands[@]}"; do
        executable="$prefix/bin/$cmd"
        [[ -x $executable && -x $keg/bin/$cmd && -f $keg/libexec/bin/$cmd && ! -L $keg/libexec/bin/$cmd &&
           $(/bin/realpath "$executable") == "$keg/libexec/bin/$cmd" &&
           $(/bin/realpath "$keg/bin/$cmd") == "$keg/libexec/bin/$cmd" ]] || exit 1
        result=$("$executable" --version) || exit 1
        [[ $result == "$cmd $version ($commit)" ]] || exit 1
        "$executable" --help >/dev/null || exit 1
    done
)
