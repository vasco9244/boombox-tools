#!/bin/bash
# Private fixtures, including dummy credentials, never leave this directory.
set -euo pipefail
# The release operator keeps their scratch work private. Verify the archived
# modes, including group/other bits, independently of their process umask.
umask 077
root=$(cd "$(dirname "$0")/.." && pwd -P)
cd "$root"
package=${BOOMBOX_TEST_PACKAGE:-$root/build/dev-current}
product=$(jq -er .product "$package/manifest.json"); version=$(<VERSION)
work=$(mktemp -d "${TMPDIR:-/tmp}/public-archive-test.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
mkdir "$work/stage" "$work/bottles" "$work/tree"
raw="$product-$version-arm64.tar.gz"
source scripts/public-release-common.sh
base=$(release_root "$product" "$version")
cp -Rp "$package/." "$work/pkg"
jq --arg version "$version" '.version=$version' "$package/manifest.json" > "$work/pkg/manifest.json"
files=(bin libexec manifest.json)
if [[ -d $work/pkg/Helpers ]]; then files+=(Helpers Resources); fi
pack() { bash packaging/create-public-archive.sh "$1" "$work/pkg" "${files[@]}"; }
refuse() {
    if "$@" > "$work/rejection" 2>&1; then echo 'ERROR Unexpected audit success' >&2; exit 1; fi
}
pack "$work/stage/$raw"
digest=$(public_hash "$work/stage/$raw")
printf '%s  %s\n' "$digest" "$raw" > "$work/stage/SHA256SUMS"
# Simulate complete test results only in the offline delivery fixture.
(
    source tests/regression.sh
    report=$work
    for name in "${checks[@]}"; do record CHECK "$name" PASS 0 fixture '' '' '' PASS; done
    for name in "${suites[@]}"; do record SUITE "test_$name" PASS 0 complete '' '' ''; done
    finish_run full
) > "$work/fixture.log"
jq --arg sha "$digest" --slurpfile summary "$work/summary.json" '
    {version,commit,sha256:$sha,automated:"passed",manual:"unverified",regression:$summary[0],
     suites:[$summary[0].results[]|select(.kind=="SUITE")|.name]}' "$work/pkg/manifest.json" > "$work/stage/verification.json"
bash scripts/audit-public-archives.sh --raw "$work/stage/$raw" "$product" "$version"
cp -Rp "$work/pkg" "$work/leak"
echo 'fixture' > "$work/leak/Resources/export-compliance.json"
bash packaging/create-public-archive.sh "$work/private.tar.gz" "$work/leak" "${files[@]}"
refuse bash scripts/audit-public-archives.sh --raw "$work/private.tar.gz" "$product" "$version"
grep -Fq 'Private assessment in archive' "$work/rejection"

# The manifest alone cannot vouch for the grant. Reject a rewritten notice
# even if the files in the altered package match its regenerated inventory.
cp -Rp "$work/pkg" "$work/changed-notice"
printf 'Changed notice\n' > "$work/changed-notice/Resources/THIRD_PARTY_NOTICES.md"
bash packaging/inventory.sh "$work/changed-notice" > "$work/changed-files.json"
jq --slurpfile entries "$work/changed-files.json" '.files=$entries[0]' "$work/pkg/manifest.json" > "$work/changed-notice/manifest.json"
refuse bash packaging/verify.sh "$work/changed-notice"
grep -Fq 'THIRD_PARTY_NOTICES.md' "$work/rejection"

keg="$work/tree/$product/$version"
mkdir -p "$keg/bin" "$keg/.brew"
cp -Rp "$work/pkg" "$keg/libexec"
for entry in "$work/pkg"/bin/*; do ln -s "../libexec/bin/${entry##*/}" "$keg/bin/${entry##*/}"; done
bash scripts/render-formula.sh "$work/stage" > "$keg/.brew/$product.rb"
jq -n --arg v "$version" '{homebrew_version:"7.0.18",built_as_bottle:true,arch:"arm64",source:{versions:{stable:$v,version_scheme:0},spec:"stable",tap:"vasco9244/boombox-tools",
    path:"/Users/fictional/Formula/sample.rb",tap_git_head:"private fixture"},built_prefix:"/Users/fictional/prefix",changed_files:[],linkage_files:[],binary_relocation_files:[],runtime_dependencies:[]}' > "$keg/INSTALL_RECEIPT.json"
jq -n --arg p "$product" --arg v "$version" --arg h "$digest" --arg url "$base/$raw" '{
    creationInfo:{creators:["Tool: https://github.com/Homebrew/brew"]},
    packages:[{name:$p,versionInfo:$v,downloadLocation:$url,licenseDeclared:"NOASSERTION",licenseConcluded:"GPL-3.0-or-later",
               checksums:[{algorithm:"SHA256",checksumValue:$h}],
               externalRefs:[{referenceLocator:("pkg:brew/vasco9244/boombox-tools/"+$p+"@"+$v)}]}]}' > "$keg/sbom.spdx.json"
stem="$product--$version.arm64_golden_gate.bottle"
bash packaging/create-public-archive.sh "$work/bottles/$stem.tar.gz" "$work/tree" "$product/$version"
jq -n --arg k "vasco9244/boombox-tools/$product" --arg p "$product" --arg v "$version" --arg root "$base" \
    --arg file "$product-$version.arm64_golden_gate.bottle.tar.gz" --arg local "$stem.tar.gz" --arg h "$(public_hash "$work/bottles/$stem.tar.gz")" '{
    ($k):{formula:{name:$p,pkg_version:$v},bottle:{root_url:$root,cellar:"any_skip_relocation",rebuild:0,
          tags:{arm64_golden_gate:{filename:$file,local_filename:$local,sha256:$h}}}}}' > "$work/bottles/$stem.json"
audit() { bash scripts/audit-public-archives.sh "$work/stage/$raw" "$1" "$product" "$version"; }
refuse audit "$work/bottles/$stem.tar.gz"
bash scripts/prepare-public-bottle.sh "$work/stage" "$work/bottles" "$work/ready"
audit "$work/ready/$stem.tar.gz"
mkdir "$work/leaked-bottle"
tar -xzf "$work/ready/$stem.tar.gz" -C "$work/leaked-bottle"
mark=bb-private-
echo "${mark}trade-v1" >>"$work/leaked-bottle/$product/$version/.brew/$product.rb"
bash packaging/create-public-archive.sh "$work/private-bottle.tar.gz" "$work/leaked-bottle" "$product/$version"
refuse audit "$work/private-bottle.tar.gz"
grep -Fq 'Private assessment in archive' "$work/rejection"
echo 'PASS private assessment rejection in archive and bottle'
refuse bash scripts/prepare-public-bottle.sh "$work/stage" "$work/bottles" "$work/ready"

bash scripts/render-formula.sh "$work/stage" "$work/ready" > "$work/final.rb"
/usr/bin/ruby -c "$work/final.rb"
grep -Fxq '  homepage "https://github.com/vasco9244/boombox-tools"' "$work/final.rb"
grep -Fxq '  license "GPL-3.0-or-later"' "$work/final.rb"
refuse grep -Eq '^[[:space:]]*version_scheme([[:space:](]|$)' "$work/final.rb"
grep -Fxq "  version \"$version\"" "$work/final.rb"
grep -Fxq "  url \"$base/$raw\"" "$work/final.rb"
grep -Fxq "    root_url \"$base\"" "$work/final.rb"
grep -Fq "$(public_hash "$work/ready/$stem.tar.gz")" "$work/final.rb"

# Check the version scheme, private SBOM fields and changed recipes even if the file contents and
# Homebrew input hash otherwise match. Repack before acceptance for each case.
cp "$keg/sbom.spdx.json" "$work/good-sbom"
cp "$keg/.brew/$product.rb" "$work/good-recipe"
cp "$keg/INSTALL_RECEIPT.json" "$work/good-receipt"
for change in custom-scheme receipt-tap sbom-tap sbom-url sbom-identity sbom-license embedded-recipe; do
    cp "$work/good-receipt" "$keg/INSTALL_RECEIPT.json"
    cp "$work/good-sbom" "$keg/sbom.spdx.json"
    cp "$work/good-recipe" "$keg/.brew/$product.rb"
    case "$change" in
        receipt-tap) jq '.source.tap="fixture/untrusted"' "$work/good-receipt" > "$keg/INSTALL_RECEIPT.json";;
        sbom-tap) jq '.packages[0].externalRefs[0].referenceLocator |= sub("/boombox-tools/"; "/tap/")' "$work/good-sbom" > "$keg/sbom.spdx.json";;
        custom-scheme) jq '.source.versions.version_scheme=1' "$work/good-receipt" > "$keg/INSTALL_RECEIPT.json";;
        sbom-url) jq '.packages[0].downloadLocation="https://example.invalid/other.tgz"' "$work/good-sbom" > "$keg/sbom.spdx.json";;
        sbom-identity) jq '.creationInfo.creators+=["Person: private fixture"]' "$work/good-sbom" > "$keg/sbom.spdx.json";;
        sbom-license) jq '.packages[0].licenseConcluded="NOASSERTION"' "$work/good-sbom" > "$keg/sbom.spdx.json";;
        embedded-recipe) echo '# edited recipe' >> "$keg/.brew/$product.rb";;
    esac
    mkdir "$work/$change"
    bash packaging/create-public-archive.sh "$work/$change/$stem.tar.gz" "$work/tree" "$product/$version"
    jq --arg k "vasco9244/boombox-tools/$product" --arg sha "$(public_hash "$work/$change/$stem.tar.gz")" \
        '.[$k].bottle.tags.arm64_golden_gate.sha256=$sha' "$work/bottles/$stem.json" > "$work/$change/$stem.json"
    refuse bash scripts/prepare-public-bottle.sh "$work/stage" "$work/$change" "$work/rejected"
    [[ ! -e $work/rejected ]] || exit 1
done

# The full accepted delivery is private. Final bytes are identical to the
# tested candidate; the product's release gate makes no remote changes.
commit=$(jq -r .commit "$work/stage/verification.json")
mkdir "$work/refs"
cat > "$work/refs/git" <<'GIT'
#!/bin/bash
set -eu
if [[ $1 == -C ]]; then shift 2; fi
case "$1 $2" in
    'rev-parse refs/heads/main') echo "$TEST_MAIN" ;;
    'rev-parse refs/tags/'*) echo "$TEST_TAG" ;;
    'merge-base --is-ancestor') [[ $3 == "$TEST_TAG" && $4 == "$TEST_TAG" ]] ;;
    'diff --no-ext-diff') exit 0 ;;
    'rev-list -1') echo "$TEST_MAIN ${TEST_PARENTS:-$TEST_TAG}" ;;
    'diff-tree -r') printf '%s\n' "${TEST_PATHS:-Formula/boombox-tools.rb}" ;;
    'ls-tree '*) printf '%s blob %s\tFormula/boombox-tools.rb\n' "${TEST_MODE:-100644}" "$TEST_TAG" ;;
    'cat-file blob') [[ $3 == "$TEST_MAIN:Formula/boombox-tools.rb" ]] || exit 1; cat "$TEST_FORMULA" ;;
    *) exit 2 ;;
esac
GIT
chmod +x "$work/refs/git"
bottle_digest=$(public_hash "$work/ready/$stem.tar.gz")
jq -n --arg c "$commit" --arg h "$digest" --arg b "$bottle_digest" \
    '{commit:$c,sha256:$h,bottle_sha256:$b,manual:"accepted",tested_at:"fixture",checks:["library","convert","write-sd"]}' > "$work/accepted.json"
promote() {
    env PATH="$work/refs:$PATH" TEST_TAG="$commit" TEST_MAIN="${TEST_MAIN:-$commit}" bash scripts/deliver.sh \
        "v$version" "$work/stage" "$work/ready" "$1" "$2"
}
promote "$work/accepted.json" "$work/promoted"
(cd "$work/promoted" && shasum -a 256 -c SHA256SUMS && shasum -a 256 -c BOTTLE-SHA256SUMS)
cmp "$work/stage/$raw" "$work/promoted/$raw"
cmp "$work/ready/$stem.tar.gz" "$work/promoted/$product-$version.arm64_golden_gate.bottle.tar.gz"
cmp "$work/final.rb" "$work/promoted/$product.rb"
refuse promote "$work/accepted.json" "$work/promoted"
for change in '.bottle_sha256="different"' '.commit="other"' '.manual="pending"' '.checks |= del(.[0])' '.checks |= del(.[1])' '.checks |= del(.[2])'; do
    jq "$change" "$work/accepted.json" > "$work/wrong.json"
    refuse promote "$work/wrong.json" "$work/rejected"
    [[ ! -e $work/rejected ]] || exit 1
done
TEST_MAIN=other refuse promote "$work/accepted.json" "$work/rejected"
[[ ! -e $work/rejected ]] || exit 1

# Owner review is a separate path. A reviewed commit may be the final
# commit itself. Exercise the actual delivery gate, including private proof.
echo "Passed review for $commit" > "$work/review.md"
jq -n --arg c "$commit" --arg h "$digest" --arg b "$bottle_digest" --arg v "$version" \
    --arg doc "$(public_hash "$work/review.md")" --arg ci "$(public_hash "$work/stage/verification.json")" \
    --arg delta "$(printf '' | shasum -a 256 | cut -d' ' -f1)" '
    {method:"review",version:$v,manual:"unverified",decision:"accepted",owner_approved:true,
     accepted_at:"2026-01-01T00:00:00Z",commit:$c,sha256:$h,bottle_sha256:$b,verification_sha256:$ci,
     review:{commit:$c,sha256:$doc,verdict:"passed"},diff_checked:true,diff_sha256:$delta,
     revalidation:{dev_ci:"passed",numeric_ci:"passed",distribution:"passed",fresh:"passed",upgrade:"passed",virtual_media:"passed"},
     untested:["device"]}' > "$work/reviewed.json"
promote "$work/reviewed.json" "$work/by-review"
cmp "$work/review.md" "$work/by-review/review.md"
cmp "$work/promoted/$product.rb" "$work/by-review/$product.rb"
for change in 'del(.review)' 'del(.method)' '.method="unknown"' '.version="0.0.0"' '.decision="pending"' \
    '.owner_approved=false' '.accepted_at="invalid"' '.commit="other"' '.review.commit="other"' \
    '.review.verdict="pending"' '.manual="accepted"' '.checks=["library"]' '.diff_checked=false' \
    '.diff_sha256=""' '.verification_sha256=""' '.sha256=""' '.bottle_sha256=""' \
    '.revalidation.upgrade="failed"' 'del(.revalidation.virtual_media)' '.untested=[]'; do
    jq "$change" "$work/reviewed.json" > "$work/wrong.json"
    refuse promote "$work/wrong.json" "$work/rejected"
    [[ ! -e $work/rejected ]] || exit 1
done
mv "$work/review.md" "$work/proof"
refuse promote "$work/reviewed.json" "$work/rejected"
printf '%s\n' "Changed review for $commit" > "$work/review.md"
refuse promote "$work/reviewed.json" "$work/rejected"
mv "$work/proof" "$work/review.md"
cp "$work/stage/verification.json" "$work/ci.json"
for change in 'del(.regression)' 'del(.regression.results[-1])' '.regression.results[0].status="BLOCKED"' \
    '.regression.results[-1].status="FAIL"' 'del(.suites[0])'; do
    jq "$change" "$work/ci.json" > "$work/stage/verification.json"
    refuse promote "$work/accepted.json" "$work/rejected"
    [[ ! -e $work/rejected ]] || exit 1
done
jq '.automated="failed"' "$work/ci.json" > "$work/stage/verification.json"
refuse promote "$work/accepted.json" "$work/rejected"
refuse promote "$work/reviewed.json" "$work/rejected"
mv "$work/ci.json" "$work/stage/verification.json"
echo 'PASS manual and review gates, missing proof, rejected decisions and mismatched candidates'

# An already verified stage may be checked again after a lost publication reply.
# New promotions must still use the tagged commit as main.
tip=1111111111111111111111111111111111111111
recheck() {
    env PATH="$work/refs:$PATH" TEST_TAG="$commit" TEST_MAIN="$tip" TEST_FORMULA="${TEST_FORMULA:-$work/final.rb}" \
        bash scripts/deliver.sh "v$version" "${accepted_stage:-$work/promoted}" "$work/ready" "${accepted_stage:-$work/promoted}/acceptance.json" "$1" "${@:2}"
}
refuse recheck "$work/rejected"
refuse recheck "$work/rejected" --recheck-published "$commit"
retry() { recheck "$1" --recheck-published "$tip"; }
TEST_PARENTS="$commit $tip" refuse retry "$work/rejected"
TEST_PARENTS="$tip" refuse retry "$work/rejected"
TEST_PATHS=$'Formula/boombox-tools.rb\nREADME.md' refuse retry "$work/rejected"
TEST_MODE=100755 refuse retry "$work/rejected"
TEST_MODE=120000 refuse retry "$work/rejected"
TEST_FORMULA="$work/good-recipe" refuse retry "$work/rejected"
[[ ! -e $work/rejected ]] || exit 1
retry "$work/rechecked"
diff -qr "$work/promoted" "$work/rechecked"
accepted_stage="$work/by-review" retry "$work/rechecked-review"
diff -qr "$work/by-review" "$work/rechecked-review"
echo changed >> "$work/by-review/review.md"
accepted_stage="$work/by-review" refuse retry "$work/rejected"
echo 'PASS exact one-Formula publication retry and strict normal promotion'

# Unknown files, free-form private data, link targets and owner metadata fail
# even when the application executable itself is unchanged.
touch "$work/pkg/libexec/extra-source.swift"
pack "$work/private-file.tgz"
refuse bash scripts/audit-public-archives.sh --raw "$work/private-file.tgz" "$product" "$version"
rm "$work/pkg/libexec/extra-source.swift"
printf 'Authorization: Bearer EXAMPLE_TOKEN_FOR_TEST\n' >> "$work/pkg/manifest.json"
pack "$work/private-value.tgz"
refuse bash scripts/audit-public-archives.sh --raw "$work/private-value.tgz" "$product" "$version"
grep -q 'Private path, credential' "$work/rejection"
if grep -q EXAMPLE_TOKEN_FOR_TEST "$work/rejection"; then echo "ERROR Test credential appeared in diagnostics" >&2; exit 1; fi
mkdir "$work/tampered"
tar -xpf "$work/ready/$stem.tar.gz" -C "$work/tampered"
entries=("$work/tampered/$product/$version/libexec/bin/"*)
entry=${entries[0]}
mode=$(stat -f %Lp "$entry")
[[ $mode == 755 ]] || exit 1
chmod 700 "$entry"
bash packaging/create-public-archive.sh "$work/changed-mode.tgz" "$work/tampered" "$product/$version"
refuse audit "$work/changed-mode.tgz"
chmod "$mode" "$entry"
link=$(find "$work/tampered" -type l -print -quit)
rm "$link"; ln -s /etc/passwd "$link"
bash packaging/create-public-archive.sh "$work/unsafe-link.tgz" "$work/tampered" "$product/$version"
refuse audit "$work/unsafe-link.tgz"
COPYFILE_DISABLE=1 /usr/bin/tar --format=ustar --uname fictional -cf - -C "$work/tree" "$product/$version" | gzip -n > "$work/owner.tgz"
refuse audit "$work/owner.tgz"
grep -q 'Noncanonical tar metadata' "$work/rejection"
echo 'PASS public archive allowlist, metadata normalization, receipt privacy and signature verification'
