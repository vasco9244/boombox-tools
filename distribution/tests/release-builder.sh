#!/bin/bash
# The real builder is exercised separately with Homebrew. Use a reporting stub
# here to check failures before the first state-changing Homebrew command.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd -P)
work=$(mktemp -d "${TMPDIR:-/tmp}/release-builder.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
cd "$work"
work=$(pwd -P)
prefix="$work/brew"
mkdir -p "$prefix"/{bin,Library/Taps,Cellar} ci/expanded project/packaging
: > project/packaging/boombox-tools.rb.in
printf '%s\n' '{"product":"boombox-tools"}' > ci/expanded/manifest.json
printf '%s\n' '{"automated":"passed","version":"1.1.0-dev"}' > ci/verification.json
cat > "$prefix/bin/brew" <<'STUB'
#!/bin/bash
set -eu
prefix=$(cd "$(dirname "$0")/.." && pwd -P)
case "$1" in
    --prefix) echo "$prefix";;
    --repository) echo "$prefix/Library/Taps/vasco9244/homebrew-boombox-tools";;
    --cellar) cat "$prefix/cellar-response";;
    *) echo "$*" >> "$prefix/unexpected-mutations"; exit 1;;
esac
STUB
chmod +x "$prefix/bin/brew"
reject() {
    if bash "$here/scripts/build-release-candidate.sh" project ci "$prefix/bin/brew" output >failure.log 2>&1; then exit 1; fi
    [[ ! -e output && ! -e $prefix/unexpected-mutations ]] || exit 1
    [[ ! -e $prefix/var/homebrew/locks/release-candidate && -z $(find . -maxdepth 1 -name '.release-build.*') ]] || exit 1
}
# Missing/wrong cellar must not leave the prefix marked busy on a retry.
reject
echo "$work" > "$prefix/cellar-response"
reject
grep -F 'outside the dedicated build prefix' failure.log >/dev/null
# Development candidate version reached the preflight. Never erase a previous tap.
echo "$prefix/Cellar" > "$prefix/cellar-response"
mkdir -p "$prefix/Library/Taps/vasco9244/homebrew-boombox-tools"
reject
grep -F 'builder already contains this tap or product' failure.log >/dev/null
echo 'PASS candidate failure cleanup, isolated cellar, existing tap, development version'
rmdir "$prefix/Library/Taps/vasco9244/homebrew-boombox-tools"
ln -s missing "$prefix/bin/boombox-writesd"
reject
grep -F 'existing command' failure.log >/dev/null
rm "$prefix/bin/boombox-writesd"

# Exercise the on-disk Homebrew link layout. No physical device or brew needed.
source "$here/scripts/installed-commands.sh"
version=1.1.0
commit=0123456789abcdef0123456789abcdef01234567
keg="$prefix/Cellar/boombox-tools/$version"
mkdir -p "$keg"/{bin,libexec/bin}
printf '{"source":{"versions":{"stable":"%s","version_scheme":0}}}\n' "$version" > "$keg/INSTALL_RECEIPT.json"
printf '{"product":"boombox-tools","version":"%s","commit":"%s","dirty":false}\n' "$version" "$commit" > "$keg/libexec/manifest.json"
for cmd in "${commands[@]}"; do
    cat > "$keg/libexec/bin/$cmd" <<'CMD'
#!/bin/bash
case "$1" in
    --version) echo "${0##*/} 1.1.0 (0123456789abcdef0123456789abcdef01234567)";;
    --help) exit 0;;
    *) exit 2;;
esac
CMD
    chmod 755 "$keg/libexec/bin/$cmd"
    ln -s "../libexec/bin/$cmd" "$keg/bin/$cmd"
    ln -s "$keg/bin/$cmd" "$prefix/bin/$cmd"
done
verify() { check_installed_commands "$prefix" "$keg" "$version" "$commit"; }
[[ ${#commands[@]} == 10 ]]
verify
cp "$keg/INSTALL_RECEIPT.json" "$work/good-receipt"
jq 'del(.source.versions.version_scheme)' "$work/good-receipt" > "$keg/INSTALL_RECEIPT.json"
verify
for change in '.source.versions.version_scheme=1' '.source.versions.stable="1.0.3"'; do
    jq "$change" "$work/good-receipt" > "$keg/INSTALL_RECEIPT.json"
    if verify; then exit 1; fi
done
cp "$work/good-receipt" "$keg/INSTALL_RECEIPT.json"
echo 'PASS fresh 1.1.0 installation with Homebrew defaults, invalid receipts rejected'
touch "$keg/bin/unexpected"
if verify; then exit 1; fi
rm "$keg/bin/unexpected"
ln -sfn "$keg/bin/boombox-export" "$prefix/bin/boombox-record"
if verify; then exit 1; fi
ln -sfn "$keg/bin/boombox-record" "$prefix/bin/boombox-record"
verify
printf '%s\n' '#!/bin/bash' 'echo invalid' > "$keg/libexec/bin/boombox-record"
if verify; then exit 1; fi
echo 'PASS ten commands, incorrect links, unexpected entries and incorrect versions'
