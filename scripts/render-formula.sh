#!/bin/bash
# Render the recipe for this repository's verified archive, without installing it.
set -euo pipefail
[[ $# == 1 || $# == 2 ]] || { echo 'Usage: render-formula.sh VERIFIED_DIRECTORY [BOTTLE_DIRECTORY]' >&2; exit 2; }
source "$(dirname "$0")/public-release-common.sh"
bottle_dir=
if [[ $# == 2 ]]; then bottle_dir=$(cd "$2" && pwd -P); fi
dir=$(cd "$1" && pwd -P)
root=$(cd "$(dirname "$0")/.." && pwd -P)
templates=("$root"/packaging/*.rb.in)
[[ ${#templates[@]} == 1 && -f ${templates[0]} ]] || exit 1
product=${templates[0]##*/}
product=${product%.rb.in}
record="$dir/verification.json"
version=$(/usr/bin/jq -er '.version|select(test("^[0-9]+\\.[0-9]+\\.[0-9]+(-[A-Za-z0-9.-]+)?$"))' "$record")
release_url=$(release_root "$product" "$version")
commit=$(/usr/bin/jq -er '.commit|select(test("^[a-f0-9]{40}$"))' "$record")
digest=$(/usr/bin/jq -er 'select(.automated=="passed")|.sha256|select(test("^[a-f0-9]{64}$"))' "$record")
archive="$product-$version-arm64.tar.gz"
cd "$dir"
[[ $(cat SHA256SUMS) == "$digest  $archive" ]] || { echo 'ERROR checksum record mismatch' >&2; exit 1; }
shasum -a 256 -c SHA256SUMS >&2
tar -xzOf "$archive" manifest.json | /usr/bin/jq -e --arg version "$version" --arg sha "$commit" --arg p "$product" \
    '.product==$p and .version==$version and .commit==$sha and .architecture=="arm64" and .minos=="27.0" and .dirty==false' >/dev/null
bottle_sha=
if [[ -n $bottle_dir ]]; then
    stem="$product--$version.arm64_golden_gate.bottle"
    json="$bottle_dir/$stem.json"
    file="$bottle_dir/$stem.tar.gz"
    bottle_sha=$(bottle_record_hash "$json" "$product" "$version")
    [[ $(public_hash "$file") == "$bottle_sha" ]] || { echo 'ERROR bottle checksum mismatch' >&2; exit 1; }
    bash "$root/scripts/audit-public-archives.sh" "$archive" "$file" "$product" "$version" >&2
fi
sed -e "s/@VERSION@/$version/g" -e "s/@COMMIT@/$commit/g" -e "s/@SHA256@/$digest/g" \
    -e "s|@RELEASE_ROOT@|$release_url|g" "${templates[0]}" | while IFS= read -r line; do
    if [[ $line == "  # BOTTLE" ]]; then
        if [[ -n $bottle_sha ]]; then
            printf '  bottle do\n    root_url "%s"\n    sha256 cellar: :any_skip_relocation, arm64_golden_gate: "%s"\n  end\n' "$release_url" "$bottle_sha"
        fi
    else printf '%s\n' "$line"; fi
done
