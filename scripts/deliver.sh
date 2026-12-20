#!/bin/bash
# Local promotion of exact, previously accepted bytes. Creates no tags or installs.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# == 5 || ( $# == 7 && $6 == --recheck-published && $7 =~ ^[0-9a-f]{40}$ ) ]] ||
    { echo 'Usage: deliver.sh TAG CANDIDATE BOTTLE_DIR ACCEPTANCE.json NEW_ABSOLUTE_DIRECTORY' >&2; exit 2; }
tools="$(pwd -P)/packaging"
tag=$1; candidate=$(/bin/realpath "$2"); bottles=$(/bin/realpath "$3"); acceptance=$(/bin/realpath "$4"); dest=$5
[[ $tag =~ ^v?[0-9]+\.[0-9]+\.[0-9]+$ && $dest == /* && ! -e $dest && ! -L $dest ]] || exit 1
sha=$(git rev-parse "refs/tags/$tag^{commit}")
main=$(git rev-parse refs/heads/main)
if [[ $main != "$sha" ]]; then
    # A lost acknowledgement can leave main one Formula commit past the source tag.
    # Only recheck an existing private stage at that exact public checkout.
    recipe=Formula/boombox-tools.rb
    [[ $# == 7 && $main == "$7" && -f $candidate/boombox-tools.rb && ! -L $candidate/boombox-tools.rb &&
       $(git rev-list -1 --parents "$main") == "$main $sha" &&
       $(git diff-tree -r --no-commit-id --no-renames --ignore-submodules=none --name-only "$sha" "$main") == "$recipe" &&
       $(git ls-tree "$main" -- "$recipe") == '100644 blob '* ]] ||
        { echo "ERROR mainとタグのSHAが一致しません" >&2; exit 1; }
fi
version=${tag#v}
archive=boombox-tools-$version-arm64.tar.gz
scratch=$(mktemp -d "${dest%/*}/.delivery.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/release" "$scratch/check" "$scratch/bottle"
cp "$candidate/$archive" "$candidate/verification.json" "$candidate/SHA256SUMS" "$scratch/release/"
cp "$acceptance" "$scratch/release/acceptance.json"
bottle_name="boombox-tools--$version.arm64_golden_gate.bottle"
cp "$bottles/$bottle_name.json" "$bottles/$bottle_name.tar.gz" "$scratch/bottle/"
cd "$scratch/release"
digest=$(shasum -a 256 < "$archive"); digest=${digest%% *}
[[ $(cat SHA256SUMS) == "$digest  $archive" ]] || exit 1
jq -e --arg sha "$sha" --arg v "$version" --arg d "$digest" '.commit==$sha and .version==$v and .sha256==$d and .automated=="passed"' verification.json >/dev/null
bottle_digest=$(shasum -a 256 < "$scratch/bottle/$bottle_name.tar.gz"); bottle_digest=${bottle_digest%% *}
jq -e --arg sha "$sha" --arg d "$digest" --arg b "$bottle_digest" '
    .commit==$sha and .sha256==$d and .bottle_sha256==$b and .manual=="accepted" and
    (.tested_at|type=="string" and length>0) and
    (.checks|type=="array" and all(.[]; type=="string" and length>0) and
             index("library")!=null and index("convert")!=null and index("write-sd")!=null)
' acceptance.json >/dev/null

bash "$tools/unpack.sh" "$archive" "$digest" "$scratch/check"
jq -e --arg sha "$sha" --arg v "$version" '.commit==$sha and .version==$v and .dirty==false' "$scratch/check/manifest.json" >/dev/null
bash "$tools/../scripts/render-formula.sh" "$scratch/release" "$scratch/bottle" > "$scratch/release/boombox-tools.rb"
if [[ $main != "$sha" ]]; then
    cmp "$candidate/boombox-tools.rb" "$scratch/release/boombox-tools.rb"
    git -C "$tools/.." cat-file blob "$main:$recipe" | cmp - "$scratch/release/boombox-tools.rb"
fi
published="boombox-tools-$version.arm64_golden_gate.bottle.tar.gz"
mv "$scratch/bottle/$bottle_name.tar.gz" "$scratch/release/$published"
mv "$scratch/bottle/$bottle_name.json" "$scratch/release/$bottle_name.json"
printf '%s  %s\n' "$bottle_digest" "$published" > "$scratch/release/BOTTLE-SHA256SUMS"
lockf -k "${dest%/*}/.delivery.lock" /bin/bash -ec '[[ ! -e $2 && ! -L $2 ]] || exit 1; mv "$1" "$2"' promote "$scratch/release" "$dest"
echo "PASS $dest"
