#!/bin/bash
# Private assessment tools. No network access, owner approvals or legal inferences.
set -euo pipefail
umask 077
export LC_ALL=C GIT_NO_REPLACE_OBJECTS=1
here=$(cd "$(dirname "$0")" && pwd -P)
project=$(cd "$here/../.." && pwd -P)
source "$project/scripts/public-release-common.sh"
die(){ echo "ERROR $*" >&2; exit 1; }
private_root(){
    [[ -d $1 && ! -L $1 ]] || die 'use a private directory'
    local dir
    dir=$(cd "$1" && pwd -P)
    [[ $dir != "$project" && $dir != "$project/"* && -O $dir && $(stat -f %Lp "$dir") == 700 ]] ||
        die 'use an owner-only directory outside the repository'
    if git -C "$dir" rev-parse --git-dir >/dev/null 2>&1; then die 'private records must be outside Git'; fi
}
render(){ jq -r --arg mode markdown --argjson subject '[]' -f "$here/export-control.jq" "$1"; }
seal(){
    local file=$1 root=$2 id dir
    private_root "$root"
    [[ -f $file && ! -L $file && -O $file && $(stat -f %Lp "$file") =~ ^[46]00$ ]] || die 'expected private input'
    jq -se 'length==1 and (.[0]|type=="object")' "$file" >/dev/null
    id=$(public_hash "$file")
    dir="$root/export-decisions"
    if [[ ! -d $dir ]]; then mkdir "$dir"; fi
    private_root "$dir"
    dir="$dir/$id"
    mkdir "$dir" || die 'never overwrite an existing decision'
    cp "$file" "$dir/export-compliance.json"
    [[ $(public_hash "$dir/export-compliance.json") == "$id" ]]
    render "$dir/export-compliance.json" >"$dir/export-compliance.md"
    chmod 400 "$dir"/export-compliance.{md,json}
    echo "$id"
}
check(){
    local stage=$1 approval=$2 subject=$3 id dir file
    private_root "$stage"
    id=$(jq -ser 'select(length==1)|.[0].export_control_sha256|select(test("^[0-9a-f]{64}$"))' "$approval")
    [[ $id =~ ^[0-9a-f]{64}$ ]] || die 'missing decision digest'
    private_root "$stage/export-decisions"
    dir="$stage/export-decisions/$id"
    private_root "$dir"
    for file in "$dir"/export-compliance.{json,md}; do
        [[ -s $file && -f $file && -O $file && ! -L $file && $(stat -f '%Lp:%l' "$file") == 400:1 ]] ||
            die 'missing or unsafe decision file'
    done
    file="$dir/export-compliance.json"
    [[ $(public_hash "$file") == "$id" ]] || die 'unreviewed assessment'
    jq -se --arg mode validate --slurpfile subject "$subject" -f "$here/export-control.jq" "$file" >/dev/null 2>&1 ||
        die 'incomplete, stale or mismatched export assessment'
    render "$file" | cmp -s - "$dir/export-compliance.md" || die 'decision text changed'
}
inspect(){
    local ci candidate previous out v commit raw bottle formula name
    ci=$(cd "$1" && pwd -P)
    candidate=$(cd "$2" && pwd -P)
    previous=$(git -C "$project" rev-parse --verify "$3^{commit}")
    private_root "$(dirname "$4")"
    mkdir "$4"
    out=$(cd "$4" && pwd -P)
    private_root "$out"
    v=$(jq -er '.version|select(test("^[0-9]+\\.[0-9]+\\.[0-9]+(-dev)?$"))' "$ci/verification.json")
    commit=$(jq -er 'select(.automated=="passed")|.commit|select(test("^[a-f0-9]{40}$"))' "$ci/verification.json")
    git -C "$project" merge-base --is-ancestor "$previous" "$commit"
    raw="$candidate/archives/boombox-tools-$v-arm64.tar.gz"
    bottle="$candidate/archives/boombox-tools-$v.arm64_golden_gate.bottle.tar.gz"
    formula="$candidate/Formula/boombox-tools.rb"
    cmp "$raw" "$ci/${raw##*/}"
    jq -e --arg sha "$(public_hash "$raw")" '.sha256==$sha' "$ci/verification.json" >/dev/null
    (cd "$ci" && shasum -a 256 -c SHA256SUMS) > "$out/checks.log"
    bash "$project/scripts/render-formula.sh" "$ci" "$candidate/bottles" >"$out/recipe" 2>>"$out/checks.log"
    cmp "$formula" "$out/recipe"
    cmp "$bottle" "$candidate/bottles/boombox-tools--$v.arm64_golden_gate.bottle.tar.gz"
    bash "$project/scripts/audit-public-archives.sh" "$raw" "$bottle" boombox-tools "$v" >>"$out/checks.log" 2>&1
    tar -xzOf "$raw" manifest.json >"$out/manifest.json"
    jq -e --arg c "$commit" --arg v "$v" '.commit==$c and .version==$v and .dirty==false' "$out/manifest.json" >/dev/null
    cmp "$ci/expanded/manifest.json" "$out/manifest.json"
    for name in LICENSE THIRD_PARTY_NOTICES.md;do
        git -C "$project" show "$commit:$name" | cmp - <(tar -xzOf "$raw" "Resources/$name")
    done
    tar -tzf "$bottle" > "$out/bottle-members.txt"
    tar -xzOf "$bottle" "boombox-tools/$v/sbom.spdx.json" > "$out/sbom.json"
    printf '%s\n%s\n' "$previous" "$commit" > "$out/revisions.txt"
    git -C "$project" diff --stat --no-ext-diff "$previous" "$commit" > "$out/changes.txt"
    git -C "$project" grep -nEi 'crypt|sha[-_]?256|aes|https?:|yt-dlp|openssl|URLSession|ffmpeg' "$commit" -- src packaging > "$out/call-sites.txt" || [[ $? == 1 ]]
    # Inspect the audited binary payload, including developer self-tests compiled into it.
    local tmp
    tmp=$(mktemp -d "$out/.inspect.XXXXXXXX")
    tar -xzf "$raw" -C "$tmp" --no-same-owner
    (cd "$tmp"
        find . -type f -print0 | while IFS= read -r -d '' name;do
            if file -b "$name" | grep -q 'Mach-O'; then
                otool -L "$name"
                strings -a "$name" | grep -Ei 'encryption_scheme|cenc-aes|CryptoKit|SHA256|https?:|yt-dlp' || [[ $? == 1 ]]
            fi
        done
    ) > "$out/linked.txt"
    rm -rf -- "$tmp"
    jq -n --arg version "$v" --arg source_commit "$commit" --arg raw_sha256 "$(public_hash "$raw")" \
       --arg bottle_sha256 "$(public_hash "$bottle")" --arg formula_sha256 "$(public_hash "$formula")" \
       '{$version,$source_commit,$raw_sha256,$bottle_sha256,$formula_sha256}' |
       jq --arg mode draft --argjson subject '[]' -f "$here/export-control.jq" >"$out/export-draft.json"
}
case ${1:-} in
    inspect) [[ $# == 5 ]]; inspect "$2" "$3" "$4" "$5";;
    seal) [[ $# == 3 ]]; seal "$2" "$3";;
    check) [[ $# == 4 ]]; check "$2" "$3" "$4";;
    private) [[ $# == 2 ]]; private_root "$2";;
    *) die 'use inspect CI_DIR CANDIDATE PREVIOUS_REV NEW_PRIVATE_DIR or seal INPUT.json PRIVATE_STAGE';;
esac
