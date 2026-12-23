#!/bin/bash
# Inspect local candidates only. Never print matched data in diagnostics.
set -euo pipefail
export LC_ALL=C COPYFILE_DISABLE=1
project=$(cd "$(dirname "$0")/.." && pwd -P)
source "$project/scripts/public-release-common.sh"
bottle=''
if [[ $# == 4 && $1 == --raw ]]; then
    raw=$(/bin/realpath "$2"); product=$3; version=$4
elif [[ $# == 4 ]]; then
    raw=$(/bin/realpath "$1"); bottle=$(/bin/realpath "$2"); product=$3; version=$4
else
    echo 'Usage: audit-public-archives.sh --raw RAW PRODUCT VERSION | RAW BOTTLE PRODUCT VERSION' >&2
    exit 2
fi
[[ $product == boombox-tools && -f "$project/packaging/$product.rb.in" && $version =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.-]+)?$ ]] || exit 2
scratch=$(mktemp -d "${TMPDIR:-/tmp}/public-audit.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
source "$project/packaging/public-members.sh"

inspect() {
    local archive=$1 mode=$2 rc
    # Reject gzip comments, embedded filenames and headers with personal times.
    [[ $(od -An -N8 -tu1 "$archive" | xargs) == '31 139 8 0 0 0 0 0' ]] || { echo 'ERROR Noncanonical gzip header' >&2; return 1; }
    gzip -dc "$archive" > "$scratch/payload.tar"
    # Never ship a private assessment, even renamed inside an allowed member.
    local mark=bb-private-
    if grep -aiE "export-(compliance[^/]*\.(md|json)|draft\.json|decisions/|postchecks/)|${mark}trade-v1" "$scratch/payload.tar" >/dev/null; then
        echo 'ERROR Private assessment in archive' >&2
        return 1
    else
        [[ $? == 1 ]] || return 1
    fi
    # Canonical USTAR excludes owner names/IDs, extended headers (ACLs,
    # resource forks, xattrs), and trailing records outside the member list.
    /usr/bin/tar --format=ustar --uid 0 --gid 0 --uname root --gname wheel \
      -cf - "@$scratch/payload.tar" | cmp -s - "$scratch/payload.tar" || { echo 'ERROR Noncanonical tar metadata' >&2; return 1; }
    public_members "$scratch/payload.tar" "$mode"
    awk '$3!="root" || $4!="wheel" {exit 1}' "$scratch/entries.details" || { echo 'ERROR Noncanonical tar metadata' >&2; return 1; }
    /usr/bin/tar --numeric-owner -tvf "$scratch/payload.tar" | awk '$3!="0" || $4!="0" {bad=1} END {exit bad}' || { echo 'ERROR Noncanonical tar IDs' >&2; return 1; }
    # The bottle embeds the reviewed recipe and SBOM. Both must use the exact
    # public repository below. The raw payload must contain no tools repo URL.
    if /usr/bin/grep -aioE 'github\.com[/:][^/[:space:]]+/[[:alnum:]_.-]+-tools[[:alnum:]_.-]*' \
        "$scratch/payload.tar" > "$scratch/repository-links"; then
        if [[ $mode != bottle ]] || ! awk '$0!="github.com/vasco9244/boombox-tools" {exit 1}' "$scratch/repository-links"; then
            echo 'ERROR Private repository in distribution candidate' >&2
            return 1
        fi
    else
        rc=$?; [[ $rc == 1 ]] || return "$rc"
    fi
    local patterns='/Users/|/private/(tmp|var/folders)/|/var/folders/|file://[^[:space:]]*/(Library|Users|private)/|-----BEGIN ([[:alnum:] ]+ )?PRIVATE KEY-----|github_pat_[[:alnum:]_]{20,}|gh[pousr]_[[:alnum:]]{20,}|AKIA[0-9A-Z]{16}|Authorization:[[:space:]]*(Bearer|Basic)[[:space:]]+[[:alnum:]/+=._-]{8,}|[[:alnum:]._%+-]+@[[:alnum:].-]+\.[A-Za-z]{2,}|Cookie:[[:space:]]*[[:alnum:]_-]+=[^[:space:]]+|# Netscape HTTP Cookie File|://[^/@[:space:]]+:[^/@[:space:]]+@'
    if /usr/bin/grep -aiEq -- "$patterns" "$scratch/payload.tar"; then
        echo 'ERROR Private path, credential or personal metadata in distribution candidate' >&2
        return 1
    else
        rc=$?; [[ $rc == 1 ]] || return "$rc"
    fi
}
inspect "$raw" raw
mkdir "$scratch/raw"
tar -xpf "$raw" --no-same-owner -C "$scratch/raw"
bash "$project/packaging/verify.sh" "$scratch/raw"
jq -e --arg p "$product" --arg v "$version" '
    .product==$p and .version==$v and .dirty==false and .signature=="ad-hoc" and .schemas==["1.0","2.0"] and
    .flags==["-swift-version","5","-O","-target","arm64-apple-macosx27.0"] and
    (.sdk|test("^[0-9]+(\\.[0-9]+)*$")) and (.os_build|test("^[0-9A-Za-z]+$")) and
    (.swift|test("^Apple Swift version [0-9.]+ [(]swiftlang-[0-9.]+ clang-[0-9.]+[)]\nTarget: arm64-apple-macosx[0-9.]+$")) and
    ((keys - ["product","version","commit","dirty","architecture","minos","sdk","swift","os_build","flags","signature","schemas","files"])==[])' \
    "$scratch/raw/manifest.json" >/dev/null
[[ -n $bottle ]] || exit 0

inspect "$bottle" bottle
mkdir "$scratch/expanded" "$scratch/candidate"
tar -xpf "$bottle" --no-same-owner -C "$scratch/expanded"
keg="$scratch/expanded/$product/$version"
diff -qr "$scratch/raw" "$keg/libexec" >/dev/null || { echo 'ERROR Bottle payload differs from verified archive' >&2; exit 1; }
bash "$project/packaging/verify.sh" "$keg/libexec"

# Verify the recipe against the reviewed public template without a bottle block.
# Homebrew embeds the recipe that was used at --build-bottle time.
archive="$product-$version-arm64.tar.gz"
digest=$(public_hash "$raw")
ln -s "$raw" "$scratch/candidate/$archive"
printf '%s  %s\n' "$digest" "$archive" > "$scratch/candidate/SHA256SUMS"
jq --arg sha "$digest" '{version,commit,sha256:$sha,automated:"passed"}' "$scratch/raw/manifest.json" > "$scratch/candidate/verification.json"
bash "$project/scripts/render-formula.sh" "$scratch/candidate" > "$scratch/recipe.rb"
cmp -s "$scratch/recipe.rb" "$keg/.brew/$product.rb" || { echo 'ERROR Bottle embeds a different Formula' >&2; exit 1; }

jq -e --arg v "$version" --arg tap "vasco9244/boombox-tools" -f "$project/packaging/public-receipt.jq" "$keg/INSTALL_RECEIPT.json" > "$scratch/receipt.json"
cmp -s "$scratch/receipt.json" "$keg/INSTALL_RECEIPT.json" || { echo 'ERROR Bottle receipt contains build-machine metadata' >&2; exit 1; }
sbom_url="$(release_root "$product" "$version")/$archive"
jq -e --arg p "$product" --arg v "$version" --arg sha "$digest" --arg tap "vasco9244/boombox-tools" --arg url "$sbom_url" '
    # SPDX free-text fields can carry personal identities. Permit only the
    # public vocabulary generated by Homebrew for this exact recipe.
    ([$p,$v,$sha,$url,"NOASSERTION","GPL-3.0-or-later","SHA256","SPDX-2.3","SPDXRef-DOCUMENT","CC0-1.0",
      "Tool: https://github.com/Homebrew/brew","PACKAGE-MANAGER","purl","PACKAGE_OF",
      ("SPDXRef-Archive-"+$p+"-src"),("SPDXRef-File-"+$p),("SBOM-SPDX-"+$p+"-"+$v),
      ("https://formulae.brew.sh/spdx/"+$p+"-"+$v+".json"),($p+"-"+$v+"-arm64.tar.gz"),
      ("pkg:brew/"+$tap+"/"+$p+"@"+$v)] as $public |
        all(..|strings; . as $s | ($public|index($s)) != null or test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"))) and
    (all(..|objects|keys[]; IN("SPDXID","spdxVersion","name","creationInfo","created","creators","dataLicense",
      "documentNamespace","documentDescribes","files","packages","relationships","fileName","checksums","algorithm",
      "checksumValue","versionInfo","filesAnalyzed","licenseDeclared","builtDate","licenseConcluded","downloadLocation",
      "copyrightText","externalRefs","referenceCategory","referenceLocator","referenceType","spdxElementId","relationshipType","relatedSpdxElement"))) and
    .creationInfo.creators==["Tool: https://github.com/Homebrew/brew"] and
    (.packages | length==1) and
    (.packages[0] | .name==$p and .versionInfo==$v and .downloadLocation==$url and
        .licenseConcluded=="GPL-3.0-or-later" and
        .checksums==[{algorithm:"SHA256",checksumValue:$sha}] and
        (.externalRefs | map(.referenceLocator))==[("pkg:brew/"+$tap+"/"+$p+"@"+$v)]) and
    ([.. | strings | select(test("^(file:|ssh:|git@)";"i"))] | length==0)' \
    "$keg/sbom.spdx.json" >/dev/null || { echo 'ERROR Unexpected bottle SBOM' >&2; exit 1; }
