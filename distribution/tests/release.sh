#!/bin/bash
# Offline tests. The operator runs real Git against a temporary tap; the gh/curl
# programs and version numbers are fixtures. No GitHub credentials or network are used.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
work=$(mktemp -d "${TMPDIR:-/tmp}/release-test.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
cd "$work"
work=$(pwd -P)
mkdir -p bin service tap
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=Test GIT_COMMITTER_NAME=Test GIT_AUTHOR_EMAIL=test@example.invalid GIT_COMMITTER_EMAIL=test@example.invalid
cp "$root/tests/fixtures/release-service.rb" bin/gh; cp bin/gh bin/curl
export PATH="$work/bin:$PATH"
[[ -x /usr/bin/ruby && $(command -v gh) == "$work/bin/gh" && $(command -v curl) == "$work/bin/curl" ]] || exit 1
git -C tap -c init.defaultBranch=main init -q
echo 'Synthetic tap' > tap/README.md
git -C tap add README.md; git -C tap commit -qm Initial
initial=$(git -C tap rev-parse HEAD)
git clone -q --bare tap service/tap.git
git -C tap remote add origin https://github.com/vasco9244/boombox-tools.git
echo '{}' > service/database.json
product=boombox-tools
fixture() {
    local name=$1 version=$2 variant=${3:-a} src="$work/$1" dir="$work/input-$1-$2-${3:-a}"
    mkdir -p "$src"/{packaging,scripts} "$dir/bottles"
    : > "$src/packaging/$name.rb.in"
    # Model the private product gate independently of the public transport.
    cat > "$src/scripts/deliver.sh" <<'GATE'
#!/bin/bash
set -eu
tag=$1; version=${tag#v}; from=$2; bottles=$3; accept=$4; dest=$5
if [[ $from == */stage/verified ]]; then
    [[ $# == 7 && $6 == --recheck-published && $7 == "$(git -C tap rev-parse HEAD)" ]] || exit 1
else
    [[ $# == 5 ]] || exit 1
fi
f=("$(dirname "$0")/../packaging/"*.rb.in); name=${f[0]##*/}; name=${name%.rb.in}
[[ $(cat "$accept") == accepted ]] || exit 1
mkdir "$dest"
stem="$name--$version.arm64_golden_gate.bottle"
cp "$accept" "$dest/acceptance.json"; cp "$bottles/$stem.json" "$dest/"
cp "$bottles/$stem.tar.gz" "$dest/$name-$version.arm64_golden_gate.bottle.tar.gz"
cp "$from/$name-$version-arm64.tar.gz" "$from/$name.rb" "$from/verification.json" "$dest/"
GATE
    echo "$variant $name raw $version" > "$dir/$name-$version-arm64.tar.gz"
    echo "$variant $name bottle $version" > "$dir/bottles/$name--$version.arm64_golden_gate.bottle.tar.gz"
    echo '{}' > "$dir/bottles/$name--$version.arm64_golden_gate.bottle.json"
    printf '  version "%s"\n# %s\n' "$version" "$variant" > "$dir/$name.rb"
    jq -n --arg version "$version" --arg commit "$(git -C tap rev-parse HEAD)" '{version:$version,commit:$commit}' > "$dir/verification.json"
    echo 'accepted' > "$dir/accept"
    bash "$root/scripts/publish-release.sh" prepare "$src" "v$version" "$dir" "$dir/bottles" "$dir/accept" "$dir/stage" >/dev/null
}
approve() {
    local dir="$work/input-$1-$2-${3:-a}" tip
    tip=$(git -C tap rev-parse HEAD)
    jq --arg tip "$tip" --arg root "$initial" '.features_approved=true|.information_approved=true|
        .public_root=$root|.release_target=$tip|.formula_base=$tip' "$dir/stage/review.json" > "$dir/approval"
}
publish() {
    local dir="$work/input-$1-$2-${3:-a}"
    bash "$root/scripts/publish-release.sh" --publish "$work/$1" "$dir/stage" "$dir/approval" "$work/tap"
}
reject() { if "$@" > "$work/rejection.log" 2>&1; then echo 'unexpected success' >&2; exit 1; fi; }
sync_tap() { git -C tap fetch -q "$work/service/tap.git" main; git -C tap merge -q --ff-only FETCH_HEAD; }
remote_tip() { git --git-dir="$work/service/tap.git" rev-parse main; }
fixture "$product" 1.3.0
jq -e '.subject.release_notes | split("## 日本語") |
    length==2 and (.[0]|startswith("## English") and contains("compilation") and contains("Compatibility") and contains("erasure")) and
    (.[1]|contains("コンピレーション") and contains("互換性") and contains("消去")) and
    all(.[]; contains("brew install") and contains("brew upgrade") and contains("brew test") and contains("boombox-tools-v1.3.0.tar.gz"))' \
    "input-$product-1.3.0-a/stage/review.json" >/dev/null
echo 'PASS English and Japanese changes, install, upgrade, compatibility, erasure and source'
fixture "$product" 2.0.0
stage=input-$product-2.0.0-a/stage
jq -e '.subject | .release_notes |
    contains("10コマンド") and contains("プロファイル") and contains("MP3・AAC・FLAC・ALAC") and
    contains("USBメモリー") and contains("JPEG") and contains("GPL-3.0-or-later") and
    contains("https://github.com/vasco9244/boombox-tools/archive/refs/tags/boombox-tools-v2.0.0.tar.gz")' "$stage/review.json" >/dev/null
private=input-$product-2.0.0-a
approve "$product" 2.0.0
for key in features_approved information_approved; do
    cp "$private/approval" saved
    jq --arg key "$key" '.[$key]=false' saved > "$private/approval"
    reject publish "$product" 2.0.0
    mv saved "$private/approval"
done
cp "$private/approval" saved
jq '.subject.formula_sha256="changed"' saved > "$private/approval"
reject publish "$product" 2.0.0
mv saved "$private/approval"
echo 'unreviewed' > "$stage/assets/extra.txt"
reject publish "$product" 2.0.0
rm "$stage/assets/extra.txt"
# The product's own acceptance is re-read at publication time, even when the
# review record and hashes for all user-visible assets are still unchanged.
cp "$stage/verified/acceptance.json" saved
echo pending > "$stage/verified/acceptance.json"
reject publish "$product" 2.0.0
mv saved "$stage/verified/acceptance.json"
cp "$private/approval" saved
jq '.public_root="0000000000000000000000000000000000000000"' saved > "$private/approval"
reject publish "$product" 2.0.0
mv saved "$private/approval"
for key in private mutable orphan-tag; do
    touch "service/$key"; reject publish "$product" 2.0.0; rm "service/$key"
done
[[ $(cat service/database.json) == '{}' && $(remote_tip) == "$initial" ]] || exit 1

# Incomplete draft, unexpected extra asset and same-name/different-data conflict.
raw="$product-2.0.0-arm64.tar.gz"; bottle="$product-2.0.0.arm64_golden_gate.bottle.tar.gz"
release="service/$product-v2.0.0"
touch "service/pause-$bottle"; reject publish "$product" 2.0.0; rm "service/pause-$bottle"
test -f "$release/$raw"
[[ ! -e service/latest ]]
touch "$release/extra"; reject publish "$product" 2.0.0; rm "$release/extra"
echo 'collision' > "$release/$raw"; reject publish "$product" 2.0.0
[[ ! -e $release/$bottle && $(remote_tip) == "$initial" ]] || exit 1
cp "$stage/assets/$raw" "$release/$raw"
touch service/extra-label; reject publish "$product" 2.0.0; rm service/extra-label
touch service/late-tag; reject publish "$product" 2.0.0; rm service/late-tag
jq -e --arg tag "$product-v2.0.0" '.[$tag].draft' service/database.json >/dev/null
test -f "$release/SHA256SUMS"
echo "incorrect checksums" > "$release/SHA256SUMS"
reject publish "$product" 2.0.0
jq -e --arg tag "$product-v2.0.0" '.[$tag].draft' service/database.json >/dev/null
cp "$stage/assets/SHA256SUMS" "$release/SHA256SUMS"
touch service/wrong-latest; reject publish "$product" 2.0.0; rm service/wrong-latest
[[ $(remote_tip) == "$initial" && $(cat service/latest) == "$product-v2.0.0" ]]
touch service/unavailable; reject publish "$product" 2.0.0; rm service/unavailable
jq -e --arg tag "$product-v2.0.0" '.[$tag].immutable and (.[$tag].draft|not)' service/database.json >/dev/null
touch service/changed; reject publish "$product" 2.0.0; rm service/changed
touch service/race; reject publish "$product" 2.0.0; rm service/race
[[ $(remote_tip) == "$initial" ]] || exit 1
# GitHub can move main successfully and the client can still lose its reply.
touch service/lost-ack; reject publish "$product" 2.0.0; rm service/lost-ack
first=$(remote_tip)
[[ $first != "$initial" ]] || exit 1
reject publish "$product" 2.0.0
[[ -z $(find "$stage/publication-results" -type f -print -quit) ]] || exit 1
mv tap stale-tap
git clone -q --no-local "$work/service/tap.git" tap
git -C tap remote set-url origin https://github.com/vasco9244/boombox-tools.git
echo newer > service/latest
publish "$product" 2.0.0
[[ $(cat service/latest) == newer ]]
[[ $(remote_tip) == "$first" ]] || exit 1
cmp "tap/Formula/$product.rb" "$stage/verified/$product.rb"

records=("$stage"/publication-results/*/result.json)
[[ ${#records[@]} == 1 && $(stat -f %Lp "${records[0]}") == 600 ]] || exit 1
jq -e --slurpfile approval "$private/approval" --arg first "$first" --arg root "$initial" '
    .schema_version==1 and .result=="verified" and .verified_at!=null and .subject==$approval[0].subject and
    .features_approved and .information_approved and .public_root==$root and .release_target==$root and .formula_base==$root and
    .release.id==1 and .release.url==("https://github.com/vasco9244/boombox-tools/releases/tag/"+.subject.tag) and
    .formula=={path:"Formula/boombox-tools.rb",commit:$first,observed_main:$first,action:"already_current"} and
    .anonymous_assets=="passed"' "${records[0]}" >/dev/null
# A retry must preserve commits outside Formula/ even if the client lost the reply.
echo 'Review the next version' >> tap/README.md
git -C tap commit -qam Documentation
git -C tap push -q "$work/service/tap.git" HEAD:main
doc_tip=$(remote_tip)
publish "$product" 2.0.0
records=("$stage"/publication-results/*/result.json)
jq -es --arg first "$first" --arg doc "$doc_tip" '
    length==2 and all(.[]; .formula.commit==$first and .anonymous_assets=="passed") and
    ([.[].formula.observed_main]|sort)==([$first,$doc]|sort)' "${records[@]}" >/dev/null
[[ $(find "$release" -type f | wc -l | tr -d ' ') == 3 && ! -e $stage/assets/publication-results ]] || exit 1
cmp "tap/Formula/$product.rb" "$stage/verified/$product.rb"
fixture "$product" 2.0.1
approve "$product" 2.0.1
next="input-$product-2.0.1-a"
# Even an ancestor in the public history cannot stand in for the source commit.
cp "$next/approval" saved
jq --arg other "$first" '.release_target=$other' saved > "$next/approval"
reject publish "$product" 2.0.1
grep -F 'release target differs from the verified source commit' "$work/rejection.log" >/dev/null
mv saved "$next/approval"
publish "$product" 2.0.1
sync_tap
[[ $(cat service/latest) == "$product-v2.0.1" ]]
cmp "tap/Formula/$product.rb" "$next/stage/verified/$product.rb"
jq -e --arg tip "$(remote_tip)" --arg doc "$doc_tip" '
    .formula.commit==$tip and .formula.observed_main==$tip and .formula.action=="advanced"
    and .subject.source_commit==$doc and .release_target==$doc' "$next"/stage/publication-results/*/result.json >/dev/null
reject publish "$product" 2.0.0
records=("$stage"/publication-results/*/result.json)
[[ ${#records[@]} == 2 ]] || exit 1
fixture "$product" 2.0.1 other; approve "$product" 2.0.1 other; reject publish "$product" 2.0.1 other
[[ $(cat service/latest) == "$product-v2.0.1" ]]
[[ $(git -C tap rev-list --count HEAD) == 4 ]] || exit 1
[[ $(git -C tap ls-tree --name-only -r HEAD | sort) == "$(printf 'Formula/%s.rb\nREADME.md' "$product")" ]] || exit 1
git -C tap diff --exit-code "$doc_tip" HEAD -- README.md
echo 'PASS offline release approval, immutable assets, anonymous verification, retry and one-Formula updates'
