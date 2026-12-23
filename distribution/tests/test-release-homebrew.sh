#!/bin/bash
# Test a fresh install or an upgrade between two candidates in a dedicated Homebrew prefix.
set -euo pipefail
fail() { echo "ERROR $*" >&2; exit 1; }
root=$(cd "$(dirname "$0")/../.." && pwd -P)
source "$root/distribution/scripts/installed-commands.sh"
development=false
if [[ ${1:-} == --development ]]; then development=true; shift; fi
installed=false
if [[ ${1:-} == --installed ]]; then installed=true; shift; fi
[[ $# == 4 || $# == 5 ]] || fail 'usage: test-release-homebrew.sh [--development] [--installed] ISOLATED_BREW NEW_DIRECTORY PORT [EARLIER] FINAL'
brew_bin=$(/bin/realpath "$1")
prefix=$(cd "$(dirname "$brew_bin")/.." && pwd -P)
[[ $brew_bin == "$prefix/bin/brew" && $prefix != /opt/homebrew && $prefix != /usr/local ]] || fail 'use a dedicated Homebrew'
active=$(command -v brew || :)
[[ ! -f $active || $(/bin/realpath "$active") != "$brew_bin" ]] || fail 'use a separate test Homebrew outside active PATH'
[[ $2 == /* && ! -e $2 && ! -L $2 && $3 =~ ^[1-9][0-9]{3,4}$ ]] || fail 'use a new absolute directory and a non-privileged port'
test_dir=$2
port=$3
(( port >= 1024 && port <= 65535 )) || fail 'invalid port'
shift 3
cases=(); for candidate in "$@"; do cases+=("$(cd "$candidate" && pwd -P)"); done
mkdir "$test_dir"
work=$(cd "$test_dir" && pwd -P)
srv="$work/server"
site="$work/site"
receiver="$work/Recipient Home"
mkdir -p "$srv" "$site/assets" "$receiver" "$work"/{cache,config,tmp,logs,bin,tree/Formula}
if [[ -n ${BREW_TEST_API_CACHE:-} ]]; then
    # Seed only the signed package catalogue. Product downloads must hit the fixture.
    mkdir -p "$work/cache/api/internal"
    cp "$BREW_TEST_API_CACHE/internal/packages.arm64_golden_gate.jws.json" "$work/cache/api/internal/"
fi
# Never run the authenticated GitHub CLI during this receiver simulation.
ln -s /usr/bin/false "$work/bin/gh"
tap=vasco9244/boombox-tools
remote=$(/usr/bin/git -C "$prefix" remote get-url origin)
base="https://localhost:$port"
github='https://github.com/vasco9244/boombox-tools'
gitenv="$receiver/.gitconfig"
GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null /usr/bin/git config --file "$gitenv" credential.helper ''
/usr/bin/git config --file "$gitenv" core.hooksPath /dev/null
/usr/bin/git config --file "$gitenv" "http.$base/.sslCAInfo" "$srv/cert.pem"
client() {
    /usr/bin/env -i HOME="$receiver" USER="$(id -un)" LOGNAME="$(id -un)" LANG=en_US.UTF-8 PATH="$work/bin:$prefix/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
      TMPDIR="$work/tmp" XDG_CONFIG_HOME="$work/config" GH_CONFIG_DIR="$work/config/gh" \
      GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$gitenv" GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/usr/bin/false SSH_ASKPASS=/usr/bin/false \
      HOMEBREW_CACHE="$work/cache" HOMEBREW_TEMP="$work/tmp" HOMEBREW_LOGS="$work/logs" HOMEBREW_NO_ANALYTICS=1 HOMEBREW_NO_AUTO_UPDATE=1 \
      HOMEBREW_NO_AUTOREMOVE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_INSTALL_UPGRADE=1 HOMEBREW_NO_ENV_HINTS=1 \
      HOMEBREW_API_AUTO_UPDATE_SECS="${HOMEBREW_API_AUTO_UPDATE_SECS:-450}" \
      HOMEBREW_BREW_GIT_REMOTE="$remote" HOMEBREW_NO_INSECURE_REDIRECT=1 HOMEBREW_CURLRC="$srv/curlrc" \
      GIT_SSL_CAINFO="$srv/trust.pem" CURL_CA_BUNDLE="$srv/trust.pem" "$@"
}
b() { client "$brew_bin" "$@"; }
g() { client /usr/bin/git -c user.name=Fixture -c user.email=fixture@example.invalid "$@"; }
tap_dir="$prefix/Library/Taps/vasco9244/homebrew-boombox-tools"
[[ $(/bin/realpath "$(b --cellar)") == "$prefix/Cellar" && $(/bin/realpath "$prefix/Library/Taps") == "$prefix/Library/Taps" &&
   $(b --prefix) == "$prefix" && -z $(b tap) && ! -L $prefix/Library/Taps/vasco9244 && ! -L $tap_dir ]] || fail 'unclean or external test installation'
product=boombox-tools
ref="$tap/$product"
[[ ! -e $prefix/Cellar/$product && ! -L $prefix/Cellar/$product ]] || fail 'test product already installed'
for cmd in "${commands[@]}"; do
    [[ ! -e $prefix/bin/$cmd && ! -L $prefix/bin/$cmd ]] || fail 'existing product command in test environment'
done
pid=
owned=false
cleanup() {
    rc=$?
    if [[ $owned == true && -d $tap_dir ]]; then
        for attempt in 1 2; do [[ ! -d $prefix/Cellar/$product ]] || b uninstall "$ref" || rc=1; done
        b untap "$tap" || rc=1
    fi
    if [[ -n $pid ]]; then kill "$pid" 2>/dev/null || :; wait "$pid" 2>/dev/null || :; fi
    rm -f -- "$srv/key.pem" "$srv/trust.pem" "$srv/curlrc"
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
# A one-day, per-test TLS certificate and per-process trust file. No hosts file,
# system Keychain, Git SSL policy, or machine-wide certificate store is modified.
(umask 077
    /usr/bin/openssl req -newkey rsa:2048 -nodes -x509 -days 1 -subj '/CN=localhost' \
      -addext 'subjectAltName=DNS:localhost,DNS:github.com' -keyout "$srv/key.pem" -out "$srv/cert.pem" >"$srv/cert.log" 2>&1)
cat /etc/ssl/cert.pem "$srv/cert.pem" > "$srv/trust.pem"
printf 'cacert = "%s"\nconnect-to = "github.com:443:127.0.0.1:%s"\n' "$srv/trust.pem" "$port" > "$srv/curlrc"
cat > "$srv/httpd.conf" <<CONF
ServerRoot "$srv"
ServerName localhost
Listen 127.0.0.1:$port
PidFile "$srv/httpd.pid"
LoadModule mpm_prefork_module /usr/libexec/apache2/mod_mpm_prefork.so
LoadModule unixd_module /usr/libexec/apache2/mod_unixd.so
LoadModule ssl_module /usr/libexec/apache2/mod_ssl.so
LoadModule authz_core_module /usr/libexec/apache2/mod_authz_core.so
LoadModule setenvif_module /usr/libexec/apache2/mod_setenvif.so
LoadModule log_config_module /usr/libexec/apache2/mod_log_config.so
LoadModule alias_module /usr/libexec/apache2/mod_alias.so
ErrorLog "$srv/error.log"
LogFormat "%m %U %>s credentials=%{credentials}e" result
CustomLog "$srv/access.log" result
SSLEngine On
SSLCertificateFile "$srv/cert.pem"
SSLCertificateKeyFile "$srv/key.pem"
DocumentRoot "$site"
SetEnvIfNoCase Authorization ".+" credentials=1
SetEnvIfNoCase Cookie ".+" credentials=1
RedirectMatch 302 "^/vasco9244/boombox-tools/releases/download/([a-zA-Z0-9.-]+)/([a-zA-Z0-9._-]+)$" "$base/assets/\$1/\$2"
<Directory "$site">
  Options None
  AllowOverride None
  <RequireAll>
    Require all granted
    Require not env credentials
  </RequireAll>
</Directory>
CONF
set -m
/usr/sbin/httpd -f "$srv/httpd.conf" -X > "$srv/start.log" 2>&1 &
pid=$!
set +m
for ((i=0; i<60; i++)); do
    kill -0 "$pid" || fail 'loopback HTTPS server did not start'
    if [[ -s $srv/httpd.pid && $(cat "$srv/httpd.pid") == "$pid" ]]; then break; fi
    sleep .1
done
[[ $(cat "$srv/httpd.pid") == "$pid" ]] || fail 'server did not bind the test port'
g init -q --bare --template= -b main "$site/tap.git"
g -C "$work/tree" init -q --template= -b main
publish_fixture() {
    candidate=$1
    formula="$candidate/Formula/$product.rb"
    version=$(sed -nE 's/^  version "([0-9]+\.[0-9]+\.[0-9]+)"$/\1/p' "$formula")
    if [[ $development == true && $candidate == "${cases[${#cases[@]}-1]}" ]]; then
        version=$(sed -nE 's/^  version "([0-9]+\.[0-9]+\.[0-9]+-dev)"$/\1/p' "$formula")
        [[ $version == "$(cat "$root/VERSION")-dev" ]] || fail 'current development candidate required'
    fi
    [[ -n $version ]] || fail 'release version required'
    tag="$product-v$version"
    raw="$product-$version-arm64.tar.gz"
    bottle="$product-$version.arm64_golden_gate.bottle.tar.gz"
    (cd "$candidate" && /usr/bin/shasum -a 256 -c SHA256SUMS)
    grep -Fq "$github/releases/download/$tag/$raw" "$formula" || fail 'unexpected source URL'
    grep -Fq "$github/releases/download/$tag" "$formula" || fail 'unexpected bottle URL'
    mkdir "$site/assets/$tag"
    cp "$candidate/archives/$raw" "$candidate/archives/$bottle" "$site/assets/$tag/"
    client /usr/bin/curl --disable --config "$srv/curlrc" --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
      "$github/releases/download/$tag/$raw" -o "$work/received-$raw"
    cmp "$work/received-$raw" "$candidate/archives/$raw"
    cp "$formula" "$work/tree/Formula/$product.rb"
    g -C "$work/tree" add "Formula/$product.rb"
    g -C "$work/tree" commit -qm "$product $version"
    g -C "$work/tree" push -q "$site/tap.git" HEAD:main
    g --git-dir="$site/tap.git" update-server-info
}
check() {
    local ref="$tap/$product" keg tagurl cached
    b test "$ref"
    keg=$(/bin/realpath "$(b --prefix "$ref")")
    [[ $keg == "$prefix/Cellar/$product/$version" ]] || fail 'unexpected installed version'
    jq -e --arg tap "$tap" '.poured_from_bottle==true and .source.tap==$tap' "$keg/INSTALL_RECEIPT.json" >/dev/null
    tagurl=$(b info --json=v2 "$ref" | jq -er '.formulae[0].bottle.stable.files.arm64_golden_gate.url')
    [[ $tagurl == "$github/releases/download/$tag/$bottle" ]] || fail 'unexpected resolved bottle URL'
    cached=$(b --cache --force-bottle "$ref")
    cmp "$cached" "$candidate/archives/$bottle"
    mkdir "$work/payload-$tag"
    COPYFILE_DISABLE=1 /usr/bin/tar -xzf "$work/received-$raw" --no-same-owner -C "$work/payload-$tag"
    diff -qr "$work/payload-$tag" "$keg/libexec"
    commit=$(jq -er '.commit | select(test("^[0-9a-f]{40}$"))' "$work/payload-$tag/manifest.json")
    check_installed_commands "$prefix" "$keg" "$version" "$commit" || fail 'installed commands differ from the candidate'
    for app in "$keg"/libexec/Helpers/*.app; do if [[ -d $app ]]; then /usr/bin/codesign --verify --strict "$app"; fi; done
    for native in "$keg"/libexec/libexec/*; do
        if [[ -f $native ]] && /usr/bin/file -b "$native" | /usr/bin/grep -q Mach-O; then /usr/bin/codesign --verify --strict "$native"; fi
    done
    for file in "$raw" "$bottle"; do
        # Homebrew may resolve a redirect with HEAD before issuing the asset GET.
        awk -v path="/vasco9244/boombox-tools/releases/download/$tag/$file" '
            ($1=="GET" || $1=="HEAD") && $2==path && $3==302 && $4=="credentials=-" {seen=1}
            END {exit !seen}
        ' "$srv/access.log" || fail 'missing anonymous redirect'
        grep -Fq "GET /assets/$tag/$file 200 credentials=-" "$srv/access.log" || fail 'missing anonymous download'
    done
    echo "PASS $product $version verified HTTPS, bottle, payload, signatures and brew test"
}
previous=
for candidate in "${cases[@]}"; do
    publish_fixture "$candidate"
    if [[ -z $previous ]]; then
        [[ -z $(find "$work/cache" -type f -name '*boombox-tools*' -print -quit) ]]
        owned=true
        b tap "$tap" "$base/tap.git"
        b trust --formula "$ref"
    else
        [[ $version != "$previous" && $(printf '%s\n' "$previous" "$version" | sort -V | head -1) == "$previous" ]] ||
            fail 'the second candidate must be a newer version'
        prev=$(g -C "$tap_dir" rev-parse HEAD)
        b update
        now=$(g -C "$tap_dir" rev-parse HEAD)
        [[ $now != "$prev" && $now == "$(g --git-dir="$site/tap.git" rev-parse HEAD)" ]] || fail 'tap did not update'
        g -C "$tap_dir" merge-base --is-ancestor "$prev" "$now"
    fi
    cmp "$formula" "$tap_dir/Formula/$product.rb"
    deps=$(b deps --direct "$ref" | LC_ALL=C sort)
    [[ $deps == $'ffmpeg\nyt-dlp' ]] || fail 'unexpected dependencies'
    if [[ -z $previous ]]; then
        b install "$ref"
        check
        b uninstall "$ref"
        [[ ! -e "$prefix/Cellar/$product" ]]
        b trust --formula "$ref"
        b install "$ref"
        b test "$ref"
        echo "PASS individual formula trust and reinstall $product $version"
    else
        mkdir -p "$work/config/boombox-tools"
        # Preserve the settings actually imported by the earlier version.
        if [[ $previous == 1.0.1 ]]; then
            printf '%s\n' '{"schema_version":1,"default_profile":"Before","profiles":{"Before":{"format":"mp3"}}}' > "$work/before.json"
            cp -n "$work/before.json" "$work/config/boombox-tools/config.json"
        else
            client "$prefix/bin/boombox-config" --show Before | jq -e '.format=="mp3"' >/dev/null
            cmp "$work/expected-profile" "$work/config/boombox-tools/config.json"
            cp "$work/expected-profile" "$work/before.json"
        fi
        b upgrade "$ref"
        cmp "$work/before.json" "$work/config/boombox-tools/config.json"
        check
    fi
    if [[ $version != 1.0.1 ]]; then
        cfg="$prefix/bin/boombox-config"
        current=$(client "$cfg" --path)
        [[ $current == "$work/config/boombox-tools/config.json" ]]
        if [[ -z $previous ]]; then [[ ! -e $current ]]; else client "$cfg" --show Before | jq -e '.format=="mp3"' >/dev/null; fi
        profile=Player
        if [[ -z $previous && ${#cases[@]} == 2 ]]; then profile=Before; fi
        jq -n --arg profile "$profile" '{schema_version:1,default_profile:$profile,profiles:{($profile):{format:"mp3"}}}' > "$work/fixture.json"
        client "$cfg" --import "$work/fixture.json"
        cp "$current" "$work/expected-profile"
        b reinstall "$ref"
        cmp "$current" "$work/expected-profile"
        b uninstall "$ref"
        cmp "$current" "$work/expected-profile"
        b install "$ref"
        b test "$ref"
        cmp "$current" "$work/expected-profile"
        client "$cfg" --show | jq -e '.format=="mp3"' >/dev/null
        echo "PASS private profiles after reinstall, uninstall and install"
    fi
    previous=$version
done
if [[ $installed == true ]]; then
    # Run tests from the exact installed build. Never select a different developer package.
    keg=$(/bin/realpath "$(b --prefix "$ref")")
    check_installed_commands "$prefix" "$keg" "$version" "$commit" || fail 'unexpected final installation'
    mkdir "$work/source"
    /usr/bin/git -C "$root" archive "$commit" tests src/common packaging | /usr/bin/tar -xf - -C "$work/source"
    /usr/bin/shasum -a 256 "$site/assets/$tag/$bottle" > "$work/final-bottle.sha256"
    printf '%s\t%s\t%s\n' "$product" "$version" "$commit" > "$work/final-commit.tsv"
    if [[ -f $work/source/tests/check-localizations.sh ]]; then
        client /bin/bash "$work/source/tests/check-localizations.sh" "$keg/libexec" >"$work/localization.log"
    fi
    for suite in profiles cover mp3_peak mp3_peak_failures mp3_input aac conversion_integrity; do
        client /usr/bin/env LC_MESSAGES=ja_JP.UTF-8 XDG_CONFIG_HOME="$work/test-$suite" BOOMBOX_TEST_PACKAGE="$keg/libexec" /bin/bash "$work/source/tests/test_$suite.sh" \
            2>&1 | tee "$work/$suite.log"
    done
    client /usr/bin/env LC_MESSAGES=ja_JP.UTF-8 /bin/bash "$work/source/tests/test_scrb2_image.sh" --collisions "$keg/bin/boombox-writesd" "$work/collisions" \
        2>&1 | tee "$work/collisions.log"
    client /usr/bin/env LC_MESSAGES=ja_JP.UTF-8 XDG_CONFIG_HOME="$work/flat-config" /bin/bash "$work/source/tests/test_flat_output.sh" --installed "$keg" "$work/installed" \
        2>&1 | tee "$work/installed.log"
    for proof in collisions/result.txt installed/result.txt installed/mp3.sha256 \
                 installed/card/result.txt installed/card/on-card.sha256 installed/card/copy-order.txt; do
        [[ -s "$work/$proof" ]] || fail "installed workflow did not produce $proof"
    done
fi
for attempt in 1 2; do [[ ! -d $prefix/Cellar/$product ]] || b uninstall "$ref"; done
[[ ! -e $prefix/Cellar/$product ]] || fail 'test keg remains'
b untap "$tap"
owned=false
[[ ! -e $tap_dir && ! -L $tap_dir ]]
for cmd in "${commands[@]}"; do
    [[ ! -e $prefix/bin/$cmd && ! -L $prefix/bin/$cmd ]] || fail 'test command remains'
done
grep -Eq 'GET /tap.git/(info/refs|objects/)' "$srv/access.log" || fail 'no anonymous Git fetch'
if grep -q 'credentials=1' "$srv/access.log"; then fail 'credentials supplied to fixture'; fi
echo 'PASS isolated release Homebrew lifecycle'
if [[ $installed == true ]]; then
    echo 'PASS final installed bottle and disposable card' | tee "$work/installed-acceptance.txt"
fi
