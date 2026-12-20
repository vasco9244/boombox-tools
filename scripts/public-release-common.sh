#!/bin/bash
# Inputs used in a public release URL must identify one product and one version.
release_root() {
    [[ $1 == boombox-tools ]] || return 1
    [[ $2 =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.-]+)?$ ]] || return 1
    printf 'https://github.com/vasco9244/boombox-tools/releases/download/%s-v%s\n' "$1" "$2"
}

public_hash() {
    local result
    result=$(/usr/bin/shasum -a 256 < "$1") || return 1
    printf '%s\n' "${result%% *}"
}

# Verify the complete mapping between brew's local file and its public asset.
bottle_record_hash() {
    local json=$1 product=$2 version=$3 release_url
    release_url=$(release_root "$product" "$version") || return 1
    /usr/bin/jq -er --arg key "vasco9244/boombox-tools/$product" --arg p "$product" --arg v "$version" --arg url "$release_url" \
        --arg local "$product--$version.arm64_golden_gate.bottle.tar.gz" --arg asset "$product-$version.arm64_golden_gate.bottle.tar.gz" '
        select(keys==[$key]) | .[$key]
        | select(.formula.name==$p and .formula.pkg_version==$v and .bottle.root_url==$url and
                 .bottle.cellar=="any_skip_relocation" and .bottle.rebuild==0 and (.bottle.tags|keys)==["arm64_golden_gate"])
        | .bottle.tags.arm64_golden_gate | select(.local_filename==$local and .filename==$asset)
        | .sha256 | select(test("^[0-9a-f]{64}$"))' "$json"
}
