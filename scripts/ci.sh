#!/bin/bash
# Build from one clean commit. Keep the tested archive and its record together.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$(pwd -P)
version=${1:-$(<VERSION)-dev}
[[ $# -le 1 && $version =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.-]+)?$ ]] || exit 1
sha=$(git rev-parse HEAD)
[[ -z $(git status --porcelain) ]] || { echo 'ERROR 未コミットの変更があります' >&2; exit 1; }
[[ $(uname -m) == arm64 && $(sw_vers -productVersion | cut -d. -f1) -ge 27 ]] || exit 1
sdk=$(xcrun --sdk macosx --show-sdk-version)
[[ ${sdk%%.*} -ge 27 ]] || exit 1
for tool in ffmpeg ffprobe yt-dlp; do command -v "$tool" >/dev/null || { echo "ERROR $tool が必要です" >&2; exit 1; }; done
mkdir -p build/deliveries
base="$root/build/deliveries"
dest="$base/$version-$sha"
[[ ! -e $dest ]] || { echo "ERROR 検証済み成果物が存在します: $dest" >&2; exit 1; }
stage=$(mktemp -d "$base/.ci.XXXXXXXX")
archive="boombox-tools-$version-arm64.tar.gz"
trap 'rc=$?; if [[ $rc != 0 ]]; then echo "ERROR 検証中のログ: $stage" >&2; fi' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
# Never build from files that an editor can change mid-run.
git clone --quiet --local --no-checkout "$root" "$stage/source"
git -C "$stage/source" checkout --quiet --detach "$sha"
cd "$stage/source"
for f in scripts/*.sh packaging/*.sh packaging/boombox-{convert,writesd,info} tests/*.sh bin/* \
         distribution/scripts/*.sh distribution/tests/*.sh; do
    case "$(head -1 "$f")" in *zsh*) /bin/zsh -n "$f";; *) /bin/bash -n "$f";; esac
done
bash tests/check-cli.sh
plutil -lint -- packaging/plists/*.plist
jq -e 'type=="object"' CLI-v1.schema.json CLI-v2.schema.json >/dev/null
export MACOSX_DEPLOYMENT_TARGET=27.0
bash scripts/build-package.sh "$stage/package" "$version" >"$stage/build.log" 2>&1
bash packaging/create-public-archive.sh "$stage/$archive" "$stage/package" Helpers Resources bin libexec manifest.json
bash scripts/audit-public-archives.sh --raw "$stage/$archive" boombox-tools "$version"
(cd "$stage" && shasum -a 256 "$archive" > SHA256SUMS)
read -r digest _ < "$stage/SHA256SUMS"
mkdir "$stage/expanded"
bash packaging/unpack.sh "$stage/$archive" "$digest" "$stage/expanded"
bash packaging/verify.sh "$stage/expanded" --build-audit
export BOOMBOX_TEST_PACKAGE="$stage/expanded"
export BOOMBOX_EVIDENCE="$stage/evidence"
mkdir "$BOOMBOX_EVIDENCE"
bash tests/run.sh >"$stage/tests.log" 2>&1
bash tests/regression.sh verify "$BOOMBOX_EVIDENCE/regression"
[[ $(git -C "$root" rev-parse HEAD) == "$sha" && -z $(git -C "$root" status --porcelain) && -z $(git status --porcelain) ]] || exit 1
jq -e --arg sha "$sha" --arg version "$version" '.commit==$sha and .version==$version and .dirty==false' "$stage/expanded/manifest.json" >/dev/null
(cd "$stage" && shasum -a 256 -c SHA256SUMS)
jq -n --argjson product "$(cat "$stage/expanded/manifest.json")" --arg digest "$digest" --arg date "$(date -u +%FT%TZ)" \
    --arg ffmpeg "$(ffmpeg -version | sed -n '1p')" --arg ffprobe "$(ffprobe -version | sed -n '1p')" --arg yt "$(yt-dlp --version)" \
    --slurpfile summary "$BOOMBOX_EVIDENCE/regression/summary.json" \
    '{commit:$product.commit,version:$product.version,sha256:$digest,verified_at:$date,automated:"passed",manual:"unverified",
      suites:[$summary[0].results[] | select(.kind=="SUITE") | .name],regression:$summary[0],
      tools:{ffmpeg:$ffmpeg,ffprobe:$ffprobe,yt_dlp:$yt}}' > "$stage/verification.json"
bash tests/regression.sh verify-record "$stage/verification.json"
bash scripts/render-formula.sh "$stage" > "$stage/boombox-tools.rb"
/usr/bin/ruby -c "$stage/boombox-tools.rb"
cd "$root"
rm -rf -- "$stage/package" "$stage/source"
# The lock serializes publication; concurrent builds never overwrite a delivery.
lockf -k "$base/publish.lock" /bin/bash -ec '
    [[ ! -e $2 ]] || exit 1
    mv "$1" "$2"
    link=$(mktemp -d "$3/build/.activate.XXXXXXXX")
    trap '\''rmdir "$link"'\'' EXIT
    ln -s "$2/expanded" "$link/current"
    mv -fh "$link/current" "$3/build/dev-current"
' publish "$stage" "$dest" "$root"
echo "PASS $dest/$archive"
cat "$dest/SHA256SUMS"
