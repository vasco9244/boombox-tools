#!/bin/bash
# Prepare release-candidate bytes BEFORE verification on the recipient and
# manual acceptance. Never repack an accepted delivery.
set -euo pipefail
export LC_ALL=C COPYFILE_DISABLE=1
[[ $# == 3 ]] || { echo 'Usage: prepare-public-bottle.sh VERIFIED_CANDIDATE BOTTLE_DIR NEW_DIR' >&2; exit 2; }
candidate=$(cd "$1" && pwd -P); bottles=$(cd "$2" && pwd -P); dest=$3
project=$(cd "$(dirname "$0")/.." && pwd -P)
source "$project/scripts/public-release-common.sh"
template=("$project"/packaging/*.rb.in)
product=${template[0]##*/}; product=${product%.rb.in}
version=$(jq -er 'select(.automated=="passed") | .version | select(test("^[0-9]+\\.[0-9]+\\.[0-9]+(-[A-Za-z0-9.-]+)?$"))' "$candidate/verification.json")
[[ $dest == /* && ! -e $dest && ! -L $dest ]] || exit 2
prefix="$product/$version"
stem="$product--$version.arm64_golden_gate.bottle"
key="vasco9244/boombox-tools/$product"
raw="$candidate/$product-$version-arm64.tar.gz"
scratch=$(mktemp -d "${dest%/*}/.public-bottle.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/tree" "$scratch/ready"
cp "$bottles/$stem.tar.gz" "$scratch/input.tar.gz"
cp "$bottles/$stem.json" "$scratch/input.json"
sha=$(public_hash "$scratch/input.tar.gz")
[[ $(bottle_record_hash "$scratch/input.json" "$product" "$version") == "$sha" ]] || { echo 'ERROR Bottle metadata differs from release' >&2; exit 1; }
source "$project/packaging/public-members.sh"
public_members "$scratch/input.tar.gz" bottle
tar -xpf "$scratch/input.tar.gz" --no-same-owner --no-xattrs --no-mac-metadata -C "$scratch/tree"
bash "$project/scripts/render-formula.sh" "$candidate" > "$scratch/expected.rb"
cmp -s "$scratch/expected.rb" "$scratch/tree/$prefix/.brew/$product.rb" || { echo 'ERROR Bottle was not built from the verified candidate recipe' >&2; exit 1; }
receipt="$scratch/tree/$prefix/INSTALL_RECEIPT.json"
jq -e --arg v "$version" --arg tap "vasco9244/boombox-tools" -f "$project/packaging/public-receipt.jq" "$receipt" > "$scratch/receipt.json"
cat "$scratch/receipt.json" > "$receipt"
bash "$project/packaging/create-public-archive.sh" "$scratch/ready/$stem.tar.gz" "$scratch/tree" "$prefix"
bash "$project/scripts/audit-public-archives.sh" "$raw" "$scratch/ready/$stem.tar.gz" "$product" "$version"
hash=$(public_hash "$scratch/ready/$stem.tar.gz")
# This receipt is private, even though the two sums identify the exact input and
# normalized candidate. brew bottle --merge must not consume the original sum.
jq --arg k "$key" --arg h "$hash" --arg original "$sha" '
    .[$k].bottle.tags.arm64_golden_gate.sha256=$h | .[$k].verified_origin_bottle_sha256=$original' \
    "$scratch/input.json" > "$scratch/ready/$stem.json"
lockf -k "${dest%/*}/.public-bottle.lock" /bin/bash -ec '[[ ! -e $2 && ! -L $2 ]] && mv "$1" "$2"' move "$scratch/ready" "$dest"
echo "PASS $hash  $stem.tar.gz"
