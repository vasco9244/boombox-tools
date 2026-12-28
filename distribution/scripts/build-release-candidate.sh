#!/bin/bash
# Exercise the exact recipient bottle before manual acceptance. Keep all release refs untouched.
set -euo pipefail
source "$(dirname "$0")/installed-commands.sh"
fail() { echo "ERROR $*" >&2; exit 1; }
[[ $# == 4 ]] || fail 'usage: build-release-candidate.sh PRODUCT_REPO CI_CANDIDATE ISOLATED_BREW NEW_DIRECTORY'
repo=$(cd "$1" && pwd -P)
candidate=$(cd "$2" && pwd -P)
brew_bin=$(/bin/realpath "$3")
dest=$(cd "$(dirname "$4")" && pwd -P)/$(basename "$4")
[[ -x $brew_bin && ! -e $dest && ! -L $dest ]] || fail 'specify an executable developer brew and a new output directory'
prefix=$("$brew_bin" --prefix)
[[ $prefix == /* && $prefix != /opt/homebrew && $prefix != /usr/local && $(/bin/realpath "$prefix") == "$prefix" && $brew_bin == "$prefix/bin/brew" ]] || fail 'use a dedicated non-default build prefix'
product=$(jq -er '.product | select(.=="boombox-tools")' "$candidate/expanded/manifest.json")
version=$(jq -er 'select(.automated=="passed")|.version|select(test("^[0-9]+\\.[0-9]+\\.[0-9]+(-[A-Za-z0-9.-]+)?$"))' "$candidate/verification.json")
[[ -f $repo/packaging/$product.rb.in ]] || fail 'repository and candidate product differ'
case "$version" in
    0.*|1.[0-3].*) ;;
    *) bash "$repo/tests/regression.sh" verify-record "$candidate/verification.json" ;;
esac
ref="vasco9244/boombox-tools/$product"
assets="https://github.com/vasco9244/boombox-tools/releases/download/$product-v$version"
raw="$product-$version-arm64.tar.gz"
published="$product-$version.arm64_golden_gate.bottle.tar.gz"
if command -v brew >/dev/null 2>&1; then
    active=$(command -v brew)
    [[ ! -f $active || $(/bin/realpath "$active") != "$brew_bin" ]] || fail 'use a dedicated build prefix outside the active PATH'
fi
work=$(mktemp -d "${dest%/*}/.release-build.XXXXXXXX")
# Reserve this dedicated prefix for the full build, bottle, and install test.
guard="$prefix/var/homebrew/locks/release-candidate"
guard_owned=false
created_tap=false
brew_cmd() {
    /usr/bin/env HOME="$work/home" XDG_CONFIG_HOME="$work/config" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
        GH_CONFIG_DIR="$work/gh" HOMEBREW_CACHE="$work/cache" HOMEBREW_LOGS="$work/logs" HOMEBREW_TEMP="$work/tmp" \
        HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ANALYTICS=1 HOMEBREW_NO_AUTOREMOVE=1 \
        "$brew_bin" "$@"
}
cleanup() {
    status=$?
    if [[ $created_tap == true ]]; then
        if [[ -d $cellar/$product ]]; then brew_cmd uninstall "$ref" || status=1; fi
        if [[ -d $tap ]]; then brew_cmd untap vasco9244/boombox-tools || status=1; fi
    fi
    rm -rf -- "$work"
    if [[ $guard_owned == true ]]; then rmdir "$guard" || status=1; fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir "$work"/{repo,home,config,original,candidate,gh,cache,logs,tmp}
if [[ -n ${BREW_TEST_API_CACHE:-} ]]; then
    mkdir -p "$work/cache/api/internal"
    cp "$BREW_TEST_API_CACHE/internal/packages.arm64_golden_gate.jws.json" "$work/cache/api/internal/"
fi
mkdir -p "${guard%/*}"
mkdir "$guard" || fail "dedicated builder busy: $guard"
guard_owned=true
tap=$(brew_cmd --repository vasco9244/boombox-tools)
cellar=$(brew_cmd --cellar)
# Resolve existing ancestors too: the builder must not write into a different prefix.
[[ $(/bin/realpath "$cellar") == "$prefix/Cellar" && $tap == "$prefix/Library/Taps/vasco9244/homebrew-boombox-tools" &&
   $(/bin/realpath "$prefix/Library/Taps") == "$prefix/Library/Taps" && ! -L $prefix/Library/Taps/vasco9244 ]] ||
    fail 'cellar or tap points outside the dedicated build prefix'
[[ ! -e $tap && ! -L $tap && ! -e $cellar/$product && ! -L $cellar/$product ]] || fail 'builder already contains this tap or product'
for cmd in "${commands[@]}"; do
    [[ ! -e $prefix/bin/$cmd && ! -L $prefix/bin/$cmd ]] || fail "existing command in builder: $cmd"
done
commit=$(jq -er '.commit | select(test("^[0-9a-f]{40}$"))' "$candidate/verification.json")
out="$work/candidate"
mkdir -p "$out/Formula" "$out/archives" "$work/repo/Formula"
# Test the final GitHub URLs even before publishing the first release. Only
# the dedicated builder cache receives CI-verified or freshly audited bytes.
seed_cache() {
    local mode=$1 input=$2 cached
    cached=$(brew_cmd --cache "$mode" "$ref")
    [[ $cached == "$work/cache/"* && ! -L $cached ]] || fail 'unexpected cache path'
    mkdir -p "${cached%/*}"
    if [[ -e $cached ]]; then cmp "$input" "$cached" || fail 'unexpected cached bytes'
    else cp "$input" "$cached"; fi
}
bash "$repo/scripts/render-formula.sh" "$candidate" > "$work/repo/Formula/$product.rb"
git_tap() {
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null /usr/bin/git -c core.hooksPath=/dev/null \
        -c user.name='Local build' -c user.email='build@example.invalid' -C "$work/repo" "$@"
}
git_tap init -q -b main
git_tap add Formula
git_tap commit -qm 'Prepare candidate'
created_tap=true
brew_cmd tap vasco9244/boombox-tools "$work/repo"
brew_cmd trust --formula "$ref"
seed_cache --build-from-source "$candidate/$raw"
brew_cmd install --build-bottle "$ref"
brew_cmd test "$ref"
(cd "$work/original" && brew_cmd bottle --json --no-rebuild --root-url="$assets" "$ref")
brew_cmd uninstall "$ref"

bash "$repo/scripts/prepare-public-bottle.sh" "$candidate" "$work/original" "$out/bottles"
bash "$repo/scripts/render-formula.sh" "$candidate" "$out/bottles" > "$out/Formula/$product.rb"
cp "$out/Formula/$product.rb" "$work/repo/Formula/$product.rb"
git_tap commit -qam 'Test final recipient bottle'
/usr/bin/git -c core.hooksPath=/dev/null -C "$tap" pull -q --ff-only "$work/repo" main
# Homebrew removes item-level trust on uninstall. Verify the exact final
# recipe before granting that one formula trust again (also needed by --cache).
cmp "$out/Formula/$product.rb" "$tap/Formula/$product.rb"
brew_cmd trust --formula "$ref"
seed_cache --force-bottle "$out/bottles/$product--$version.arm64_golden_gate.bottle.tar.gz"
brew_cmd install "$ref"
brew_cmd test "$ref"
keg=$(/bin/realpath "$(brew_cmd --prefix "$ref")")
[[ $keg == "$cellar/$product/$version" ]] || fail 'unexpected installation directory'
jq -e '.poured_from_bottle == true' "$keg/INSTALL_RECEIPT.json" >/dev/null || fail 'Homebrew did not install the bottle'
diff -qr "$candidate/expanded" "$keg/libexec"
bash "$repo/packaging/verify.sh" "$keg/libexec"
check_installed_commands "$prefix" "$keg" "$version" "$commit" || fail 'installed commands differ from the candidate'
brew_cmd uninstall "$ref"
brew_cmd untap vasco9244/boombox-tools
created_tap=false
cp "$candidate/$raw" "$out/archives/$raw"
cp "$out/bottles/$product--$version.arm64_golden_gate.bottle.tar.gz" "$out/archives/$published"
(cd "$out" && shasum -a 256 "archives/$raw" "archives/$published" "Formula/$product.rb" > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
lockf -k "${dest%/*}/.release-candidate-output.lock" /bin/bash -ec '[[ ! -e $2 && ! -L $2 ]] || exit 1; mv "$1" "$2"' save "$out" "$dest"
echo "PASS GitHub Release candidate $dest"
