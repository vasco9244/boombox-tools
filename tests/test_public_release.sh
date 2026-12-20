#!/bin/bash
# Exercise release identity checks without remote access or GitHub credentials.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/public-release-common.sh
work=$(mktemp -d "${TMPDIR:-/tmp}/release-id.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
reject() { if "$@" > /dev/null 2>&1; then echo 'ERROR Unexpected release identity acceptance' >&2; exit 1; fi; }
template=(packaging/*.rb.in)
product=${template[0]##*/}; product=${product%.rb.in}
version=$(<VERSION)
tap="vasco9244/boombox-tools/$product"
release="https://github.com/vasco9244/boombox-tools/releases/download/$product-v$version"
[[ $(release_root "$product" "$version") == "$release" ]]
reject release_root other-product "$version"
reject release_root "$product" '1.0.1/../private'
hash=$(shasum -a 256 < /dev/null); hash=${hash%% *}
jq -n --arg p "$product" --arg v "$version" --arg key "$tap" --arg hash "$hash" --arg root "$release" '
    {($key):{formula:{name:$p,pkg_version:$v},bottle:{root_url:$root,cellar:"any_skip_relocation",rebuild:0,
       tags:{arm64_golden_gate:{filename:($p+"-"+$v+".arm64_golden_gate.bottle.tar.gz"),
             local_filename:($p+"--"+$v+".arm64_golden_gate.bottle.tar.gz"),sha256:$hash}}}}}' > "$work/valid"
[[ $(bottle_record_hash "$work/valid" "$product" "$version") == "$hash" ]]
for change in '.[$k].bottle.root_url += "/downloads"' '.[$k].formula.name = "other"' \
    '.[$k].bottle.tags.arm64_golden_gate.filename = "other.tgz"' '.[$k].bottle.tags.arm64_golden_gate.local_filename="../elsewhere"' \
    '.[$k].bottle.rebuild=2' '.[$k].formula.pkg_version="1.0.2"' '.[$k].bottle.tags.extra={}' '.wrong = .[$k]'; do
    jq --arg k "$tap" "$change" "$work/valid" > "$work/invalid"
    reject bottle_record_hash "$work/invalid" "$product" "$version"
done
echo 'PASS fixed product release URL, public asset names, version, platform and SHA-256 mapping'
