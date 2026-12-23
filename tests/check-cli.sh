#!/bin/bash
# Compare source entries, the release inventory, CLI schema, recipe and help.
# No compiler, application permissions, network access or removable media needed.
set -euo pipefail
export LC_ALL=C
cd "$(dirname "$0")/.."
/usr/bin/osascript -l JavaScript tests/check_docs.js "$PWD"
target=$(<VERSION)
[[ $target =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
if grep -Eq '^[[:space:]]*version_scheme([[:space:](]|$)' packaging/boombox-tools.rb.in; then
    echo 'ERROR Expected Homebrew default version ordering' >&2
    exit 1
fi
grep -Fq 'Version 3, 29 June 2007' LICENSE
grep -Fxq 'SPDX-License-Identifier: GPL-3.0-or-later' THIRD_PARTY_NOTICES.md
grep -Fxq '  license "GPL-3.0-or-later"' packaging/boombox-tools.rb.in
for notice in LICENSE THIRD_PARTY_NOTICES.md; do
    grep -Fxq "Resources/$notice" packaging/public-files.txt
done
echo 'PASS GPL-3.0-or-later notice, Formula and package inventory'
work=$(mktemp -d "${TMPDIR:-/tmp}/boombox-cli.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
package=$work/package
mkdir -p "$package/bin" "$package/Resources/help" "$package/libexec" "$work/dev/bin" "$work/dev/packaging" "$work/dev/build"
ln -s "$package" "$work/dev/build/dev-current"
cp packaging/dev-entry.sh "$work/dev/packaging/"
cp -RP bin/. "$work/dev/bin/"
cp packaging/help/*.txt "$package/Resources/help/"
cp packaging/display.sh "$package/libexec/"
cp packaging/messages.en.json "$package/Resources/"
cp packaging/boombox-{convert,writesd,info} "$package/libexec/"
commit=0123456789abcdef0123456789abcdef01234567
printf '{"product":"boombox-tools","version":"%s-dev","commit":"%s","schemas":["1.0","2.0"]}\n' "$target" "$commit" > "$package/manifest.json"
printf '%s\n' boombox-{tracks,export,record,info,import-file,import-ytdlp,orphans,convert,writesd,config} | sort > "$work/expected"
( cd bin && printf '%s\n' * ) | sort > "$work/entries"
sed -n 's|^bin/||p' packaging/public-files.txt | sort > "$work/inventory"
jq -er '.properties.command.enum[]' CLI-v1.schema.json | sort > "$work/schema"
sed -n '/commands = %w\[/,/^ *\]/p' packaging/boombox-tools.rb.in | grep -Eo 'boombox-[a-z-]+' | sort > "$work/formula"
for list in entries inventory schema formula; do
    diff -u "$work/expected" "$work/$list"
done
while IFS= read -r cmd; do
    [[ -L bin/$cmd && -x bin/$cmd && $(readlink "bin/$cmd") == ../packaging/dev-entry.sh ]]
    grep -Fq "\`$cmd\`" README.md
    grep -Fq "\`$cmd\`" README.ja.md
    install -m 755 packaging/launch.sh "$package/bin/$cmd"
    [[ $("$work/dev/bin/$cmd" --version) == "$cmd $target-dev ($commit)" ]]
    "$work/dev/bin/$cmd" --help > "$work/help"
    grep -Fq "$cmd" "$work/help"
    grep -Fq -- --capabilities "$work/help"
    "$work/dev/bin/$cmd" --capabilities | jq -er 'select(.events|length>0)|.command' >> "$work/streams" || [[ $? == 4 ]]
done < "$work/expected"
jq -er '.properties.command.enum[]' CLI-v2.schema.json | sort > "$work/v2"
diff -u "$work/streams" "$work/v2"
echo 'PASS 10 CLI names, dev links, launchers, help, version, schema, inventory and Formula'
