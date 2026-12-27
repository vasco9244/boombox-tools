#!/bin/bash
# Prepare privately. Publication requires separate release and information approvals.
set -euo pipefail
export LC_ALL=C GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1
umask 077
control="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/export-control.sh"
repository=vasco9244/boombox-tools
api_root="repos/$repository"
fail() { echo "ERROR $*" >&2; exit 1; }
hash_file() { shasum -a 256 < "$1" | cut -d' ' -f1; }
sha() { [[ $1 =~ ^[0-9a-f]{40}$ ]] || fail 'expected a full Git commit SHA'; }
product_names() {
    local templates=("$repo"/packaging/*.rb.in)
    [[ ${#templates[@]} == 1 && -f ${templates[0]} ]] || fail 'expected one product template'
    product=${templates[0]##*/}; product=${product%.rb.in}
    case "$product" in boombox-tools) ;; *) fail 'unknown product';; esac
    [[ $tag =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || fail 'expected a numeric product release tag vX.Y.Z'
    version=${tag#v}
    release_tag="$product-$tag"
    local changes=""
    if [[ $version == 1.2.0 ]]; then
        changes='

### 1.2.0 の変更点

- 変換前に `boombox-convert --dry-run` で、変換・無変換コピー・除外の予定を確認できます。変換と媒体の検査では、対象の検索を始めた時点から進行状況をお知らせします。
- 録音を中断したときに同じ曲を二重に数えず、再開時に照合済みの曲と保存待ちの曲を区別します。停止・警告・失敗の理由と、保存できた曲数を確認できます。
- 将来のGUIや自動処理に向けて、対応コマンドに `--events` を追加しました。進捗と結果を1行ずつJSONで受け取り、検証済みの変換音源と書き込み計画をパスとSHA-256で照合できます。
- `boombox-writesd --events --dry-run` は消去・コピーを行わず、書き込み計画だけを返します。実際の書き込みには従来どおり端末での確認が必要です。通常のCLI、TSV、単一JSONも引き続き使えます。

### 利用上の注意'
    elif [[ $version == 1.1.1 ]]; then
        changes='

- 変換と無変換コピーの保存先を `work/` から `converted/` に変更しました。旧フォルダの内容はそのまま残ります。変換結果だけを書き込むには、変換後に表示される `--dry-run` の例で対象を確認してください。
- 書き込み対象が0曲のときは、カードやUSBメモリーの中身を調べずに終了し、原因と対処方法を表示します。対象があるときは、既存ファイルの検査開始をお知らせします。'
    fi
    notes="Boombox Tools $version は Apple Silicon 搭載 Mac（macOS 27 以降）用の10コマンドを収録しています。$changes

- 個人用プロファイルで変換と書き込みの条件を共用できます。変換入力は M4A（AAC・ALAC）、FLAC、MP3 です。MP3 から AAC、MP3・AAC からロスレスへの変換は行いません。
- MP3・AAC・FLAC・ALAC を対応する SDカード・USBメモリーに書き込めます。再生可能な形式と曲順は機器によって異なります。消去前にバックアップを取り、完了まで音源と媒体を変更しないでください。
- 書き出し・録音時に不足するアートワークを同じ曲から補完し、PNG・WebP を JPEG に変換します。

[Corresponding source, including build and installation scripts](https://github.com/$repository/archive/refs/tags/$release_tag.tar.gz) (GPL-3.0-or-later)"
    local major=${version%%.*} minor=${version#*.}
    required=true
    case "$major.${minor%%.*}" in 0.*|1.0|1.1|1.2) required=false;; esac
    if [[ $required == true ]]; then
        local en="See the tagged source and documentation for changes in $version." ja="この版の変更点はタグのソースと文書で確認してください。"
        if [[ $version == 1.3.0 ]]; then
            en="The CLI and guides now support English and Japanese. Playlists become tagged compilation albums. Existing M3U8 files are preserved and no new lists are written."
            ja="表示と文書が日英に対応しました。プレイリストはコンピレーションとしてタグを設定します。既存のM3U8を残し、新規作成はしません。"
        elif [[ $version == 1.4.0 ]]; then
            en='- The CLI now uses English. Remove --language, --set-language and --clear-language. Use boombox-config --preferences for artist settings only. Keep a backup of invalid profiles and correct their names.
- Use boombox-record --test --playlist "Mix" for Music-only capture. Remove --direct, --blackhole, --soundsource, --device NAME and --devices. Virtual inputs are no longer supported.
- Use boombox-tracks --list for both producers and boombox-export --output ./out --playlist "Mix" instead of a trailing directory. Use --format mp3, --format aac, --format alac or --format flac instead of --mp3, --aac, --alac or --flac. Replace --reverse or -r with --descending and -s with --shuffle.
- Preview conversion first. Previous output under work/ is now eligible input. Resume only with identifiable playlist records, matching original settings and canonical compilation tags. Keep uncertain work intact and use an empty folder.'
            ja='- CLIの表示は英語です。--language、--set-language、--clear-language を外してください。boombox-config --preferences は選曲者名と設定の有無を示します。不正な機器名はバックアップを取って修正してください。
- boombox-record --test --playlist "Mix" でMusicだけを直接録音します。--direct、--blackhole、--soundsource、--device NAME、--devices は廃止しました。仮想入力は使用しません。
- 書き出し・録音の候補一覧は boombox-tracks --list に統一しました。保存先を末尾に置く例は boombox-export --output ./out --playlist "Mix" に変更してください。--mp3、--aac、--alac、--flac は --format mp3 などに、--reverse と -r は --descending に、-s は --shuffle に置き換えてください。
- 旧出力先 work/ も変換元に含まれます。先に予定を確認してください。再開には所属の分かる記録、一致する初回設定、正規のコンピレーションタグが必要です。照合できない場合は既存ファイルを残し、空の保存先で始めてください。'
        fi
        notes="## English

### Changes in $version

$en

### Install or upgrade

    brew tap vasco9244/boombox-tools https://github.com/$repository.git
    brew trust --formula vasco9244/boombox-tools/boombox-tools
    brew install vasco9244/boombox-tools/boombox-tools

For an existing installation finish active jobs, run \`brew update\` followed by \`brew upgrade vasco9244/boombox-tools/boombox-tools\` and verify with \`brew test vasco9244/boombox-tools/boombox-tools\`.

### Compatibility and precautions

Requires Apple Silicon and macOS 27 or later. Check profile names and limits before use. Start new playlist jobs in empty folders. Back up removable media. Entering its exact name authorizes erasure of user data, including hidden files. Press Return alone to cancel.

[Corresponding source](https://github.com/$repository/archive/refs/tags/$release_tag.tar.gz) (GPL-3.0-or-later)

## 日本語

### $version の変更点

$ja

### 導入と更新

    brew tap vasco9244/boombox-tools https://github.com/$repository.git
    brew trust --formula vasco9244/boombox-tools/boombox-tools
    brew install vasco9244/boombox-tools/boombox-tools

更新時は処理の終了を待ち、\`brew update\`、\`brew upgrade vasco9244/boombox-tools/boombox-tools\` の順に実行し、\`brew test vasco9244/boombox-tools/boombox-tools\` で確認してください。

### 互換性と注意事項

機器名と上限を確認してください。新しいプレイリストは空の作業フォルダから開始してください。媒体名の入力で隠し項目を含む利用者データの消去を承認します。空のままReturnで中止します。

$notes"
    fi
    raw="$product-$version-arm64.tar.gz"
    stem="$product--$version.arm64_golden_gate.bottle"
    bottle="$product-$version.arm64_golden_gate.bottle.tar.gz"
    recipe="Formula/$product.rb"
    expected_names=("$raw" "$bottle" SHA256SUMS)
}
make_assets() {
    local output=$1 verified=$2 name
    mkdir "$output"
    for name in "$raw" "$bottle"; do cp "$verified/$name" "$output/$name"; done
    (cd "$output" && shasum -a 256 "$raw" "$bottle" > SHA256SUMS)
    for name in "${expected_names[@]}"; do
        [[ $(stat -f '%z' "$output/$name") -lt 2147483648 ]] || fail 'asset exceeds the GitHub file limit'
    done
}
review_subject() {
    local verified=$1 assets=$2
    jq -n --arg repository "$repository" --arg product "$product" --arg tag "$release_tag" \
       --arg commit "$(jq -er .commit "$verified/verification.json")" --arg raw "$(hash_file "$assets/$raw")" \
       --arg bottle "$(hash_file "$assets/$bottle")" --arg sums "$(hash_file "$assets/SHA256SUMS")" \
       --arg acceptance "$(hash_file "$verified/acceptance.json")" --arg notes "$notes" --arg formula "$(hash_file "$verified/$product.rb")" \
       '{repository:$repository,product:$product,tag:$tag,release_notes:$notes,source_commit:$commit,
         acceptance_sha256:$acceptance,raw_sha256:$raw,bottle_sha256:$bottle,checksums_sha256:$sums,formula_sha256:$formula}'
}
prepare() {
    [[ $# == 6 ]] || fail 'usage: publish-release.sh prepare PRODUCT_REPO vX.Y.Z CI_DIR FINAL_BOTTLES ACCEPTANCE.json NEW_PRIVATE_STAGE'
    repo=$(cd "$1" && pwd -P); tag=$2; product_names
    local dest workdir
    dest=$(cd "$(dirname "$6")" && pwd -P)/$(basename "$6")
    if [[ $required == true ]]; then bash "$control" private "${dest%/*}"; fi
    [[ ! -e $dest && ! -L $dest ]] || fail 'stage already exists'
    work=$(mktemp -d "${dest%/*}/.private-stage.XXXXXX")
    trap 'rm -rf -- "$work"' EXIT
    workdir="$work/stage"
    mkdir "$workdir"
    bash "$repo/scripts/deliver.sh" "$tag" "$3" "$4" "$5" "$workdir/verified"
    make_assets "$workdir/assets" "$workdir/verified"
    review_subject "$workdir/verified" "$workdir/assets" | jq --argjson required "$required" '
        {subject:.,features_approved:false,information_approved:false,
        public_root:null,release_target:null,formula_base:null} +
        (if $required then {export_control_sha256:null} else {} end)' > "$workdir/review.json"
    lockf -k "${dest%/*}/.release-stage.lock" /bin/bash -ec '[[ ! -e $2 && ! -L $2 ]] || exit 1; mv "$1" "$2"' save "$workdir" "$dest"
    echo "Prepared private review $dest"
}
api() { gh api --hostname github.com "$@"; }
remote_head() { api "$api_root/git/ref/heads/main" | jq -er '.object | select(.type=="commit") | .sha'; }
release_lookup() {
    # The authenticated listing includes drafts. Pagination and errors are significant.
    api "$api_root/releases?per_page=100" --paginate --slurp | jq -ce --arg tag "$release_tag" \
        '[.[][] | select(.tag_name==$tag)] | if length<=1 then (.[0] // {}) else error("duplicate release") end'
}
tags_for_release() {
    api "$api_root/git/matching-refs/tags/$release_tag" | jq -ce --arg tag "refs/tags/$release_tag" '[.[]|select(.ref==$tag)]'
}
check_tag_target() {
    local tags=$1 name=${2:-$release_tag} object point depth=0
    object=$(jq -es --arg ref "refs/tags/$name" '
        select(length==1 and (.[0]|length)==1 and .[0][0].ref==$ref) | .[0][0].object' <<<"$tags") ||
        fail "missing or ambiguous tag $name"
    # An annotated tag names another Git object, possibly itself a tag.
    while :; do
        point=$(jq -er '.sha' <<<"$object"); sha "$point"
        case $(jq -er '.type' <<<"$object") in
            commit) break ;;
            tag)
                (( depth < 16 )) || fail 'excessive tag indirection'
                object=$(api "$api_root/git/tags/$point" | jq -es --arg id "$point" --arg name "$name" --argjson depth "$depth" '
                    select(length==1 and .[0].sha==$id and ($depth>0 or .[0].tag==$name)) | .[0].object') ||
                    fail "cannot resolve tag $name"
                depth=$((depth+1)) ;;
            *) fail "tag does not resolve to a commit: $name" ;;
        esac
    done
    [[ $point == "$release_target" ]] || fail "unexpected published tag target: $name"
}
check_product_tag() {
    local refs
    refs=$(api "$api_root/git/ref/tags/$tag" | jq -esc '.') || fail "cannot fetch product tag $tag"
    check_tag_target "$refs" "$tag"
}
before_transfer() {
    [[ $required == true ]] || return 0
    check_product_tag
    # Validate the private record last, after any potentially slow API reads.
    check_control
}
asset_snapshot() {
    api "$api_root/releases/$release_id/assets?per_page=100" --paginate --slurp |
        jq -ce 'add | if type=="array" then . else error("missing asset list") end'
}
asset_checks() {
    local mode=$1 rows=$2 file digest
    jq -e --arg raw "$raw" --arg bottle "$bottle" \
        'all(.[]; .state=="uploaded" and (.label==null or .label=="") and (.name==$raw or .name==$bottle or .name=="SHA256SUMS"))
         and ([.[].name]|length==(unique|length))' <<<"$rows" >/dev/null || fail 'unexpected asset or incomplete upload'
    for file in "${expected_names[@]}"; do
        digest=$(jq -r --arg f "$file" '.[]|select(.name==$f)|.digest' <<<"$rows")
        if [[ -z $digest && $mode == partial ]]; then continue; fi
        [[ $digest == "sha256:$(hash_file "$assets/$file")" ]] || fail "missing or conflicting asset $file"
    done
}
check_release() {
    jq -e --arg tag "$release_tag" --arg point "$release_target" --arg body "$notes" \
        '.tag_name==$tag and .name==$tag and .target_commitish==$point and .prerelease==false and .body==$body
         and (.id|type=="number")' <<<"$1" >/dev/null || fail 'existing release differs from reviewed metadata'
}
public_download() {
    # Resolve curl before clearing the environment. -q disables the user config.
    local curl_bin
    curl_bin=$(command -v curl)
    /usr/bin/env -i HOME="$work/empty" PATH=/usr/bin:/bin "$curl_bin" -q --fail --silent --show-error --location \
        --proto '=https' --proto-redir '=https' --retry 3 --retry-all-errors --output "$2" "$1"
}
check_formula() {
    local head=$1 current prior
    same_formula=false
    if git -C "$tap" cat-file -e "$head:$recipe" 2>/dev/null; then
        [[ $(git -C "$tap" ls-tree "$head" -- "$recipe") == '100644 blob '* ]] || fail 'unsafe current Formula mode'
        git -C "$tap" show "$head:$recipe" > "$work/previous.rb"
        if cmp -s "$work/previous.rb" "$verified/$product.rb"; then same_formula=true; return; fi
        current=$(sed -nE 's/^  version "([0-9]+\.[0-9]+\.[0-9]+)"$/\1/p' "$work/previous.rb")
        [[ $current =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail 'cannot establish the previous version'
        prior=$(printf '%s\n' "$version" "$current" | sort -V | head -1)
        [[ $prior == "$current" && $current != "$version" ]] || fail 'cannot replace a version or move a Formula backwards'
    fi
}
update_formula() {
    local head=$1 tree commit
    [[ $(remote_head) == "$head" ]] || fail 'tap changed; fetch and review its new main before retrying'
    if [[ $same_formula == true ]]; then
        formula_commit=$(git -C "$tap" log -1 --first-parent --format=%H "$head" -- "$recipe")
        sha "$formula_commit"
        [[ $(git -C "$tap" rev-parse "$formula_commit:$recipe") == "$(git -C "$tap" rev-parse "$head:$recipe")" ]] || fail 'cannot identify the published Formula commit'
        observed_main=$head; formula_action=already_current
        echo "Already current $recipe $formula_commit"
        return
    fi
    # Base the new tree on the whole audited public tree; change exactly one path.
    tree=$(git -C "$tap" rev-parse "$head^{tree}")
    jq -n --arg tree "$tree" --arg path "$recipe" --rawfile formula "$verified/$product.rb" \
        '{base_tree:$tree,tree:[{path:$path,mode:"100644",type:"blob",content:$formula}]}' > "$work/tree.json"
    cmp "$verified/$product.rb" <(jq -jr '.tree[0].content' "$work/tree.json") || fail 'Formula bytes changed in the API request'
    before_transfer
    tree=$(api "$api_root/git/trees" -X POST --input "$work/tree.json" | jq -er .sha); sha "$tree"
    jq -n --arg tree "$tree" --arg parent "$head" --arg message "$release_tag" \
        '{tree:$tree,parents:[$parent],message:$message,author:{name:"Homebrew Tap",email:"tap@example.invalid"},
          committer:{name:"Homebrew Tap",email:"tap@example.invalid"}}' > "$work/commit.json"
    before_transfer
    commit=$(api "$api_root/git/commits" -X POST --input "$work/commit.json" | jq -er .sha); sha "$commit"
    before_transfer
    api "$api_root/git/refs/heads/main" -X PATCH -f sha="$commit" -F force=false |
       jq -e --arg commit "$commit" '.object.sha==$commit' >/dev/null
    formula_commit=$commit; observed_main=$commit; formula_action=advanced
    echo "Updated $recipe $commit"
}
check_control() {
    [[ $required == true ]] || return 0
    bash "$control" check "$stage" "$approval" "$work/subject.json"
}
check_history() {
    local mark="bb-private-" treeish=$1
    # Check past commits as well as the visible tip. Do not echo matches.
    git -C "$tap" log --full-history --format= --name-only "$treeish" > "$work/names"
    if grep -iE '(^|/)export-(compliance.*\.(md|json)|draft\.json|decisions/|postchecks/)' "$work/names" >/dev/null; then
        fail 'private record in source history'
    else [[ $? == 1 ]] || fail 'cannot inspect history'; fi
    git -C "$tap" rev-list --objects --no-object-names "$treeish" | git -C "$tap" cat-file --batch |
        { grep -aF "${mark}trade-v1" >/dev/null && exit 1; [[ $? == 1 ]]; } || fail 'private marker or unreadable object in release'
}
anonymous_source() {
    # Compare every path, byte, executable bit and symlink target. GitHub
    # chooses the enclosing directory and may change compression parameters.
    local ref=$1 archive="$work/$1.tar.gz" dir="$work/source-$1" tree
    public_download "https://github.com/$repository/archive/refs/tags/$ref.tar.gz" "$archive"
    tar -tzf "$archive" | awk -F/ '
        NR==1 {top=$1}
        $1!=top || !length(top) || NF<2 || /(^|\/)(\.\.?|\.git)(\/|$)/ {bad=1}
        END {exit (bad || !NR)}' || fail 'unsafe source archive'
    mkdir "$dir"
    tar -xzf "$archive" --strip-components 1 --no-same-owner -C "$dir"
    (
        unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
        export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
        cd "$dir"
        git init -q --template= -b audit
        git -c core.filemode=true -c core.autocrlf=false add -f --all
        git write-tree
    ) > "$work/tree"
    tree=$(git -C "$tap" rev-parse "$release_target^{tree}")
    [[ $(cat "$work/tree") == "$tree" ]] || fail 'anonymous source differs from reviewed commit'
}
begin_postcheck() {
    local dir="$stage/export-postchecks"
    [[ -d $dir ]] || mkdir "$dir"
    bash "$control" private "$dir"
    result=$(mktemp -d "$dir/check.XXXXXXXX")
    jq -n --slurpfile decision "$approval" --arg at "$(date -u +%FT%TZ)" \
       '{private_record:("bb-private-"+"trade-v1"),started_at:$at,export_control_sha256:$decision[0].export_control_sha256,
         subject:$decision[0].subject,requires_result:true}' > "$result/attempt.json"
}
save_postcheck() {
    jq -n --slurpfile decision "$approval" --arg at "$(date -u +%FT%TZ)" \
       --arg source "$(hash_file "$work/$release_tag.tar.gz")" --arg tree "$(cat "$work/tree")" \
       --arg tag_sha "$(hash_file "$work/$tag.tar.gz")" --arg url "https://github.com/$repository/archive/refs/tags/$release_tag.tar.gz" \
       '{private_record:("bb-private-"+"trade-v1"),checked_at:$at,export_control_sha256:$decision[0].export_control_sha256,source_tree:$tree,
         source_url:$url,source_sha256:$source,product_tag_archive_sha256:$tag_sha,
         subject:$decision[0].subject,anonymous_source:"passed",anonymous_assets:"passed"}' > "$result/result.json"
}
publish() {
    [[ $# == 4 ]] || fail 'usage: publish-release.sh --publish PRODUCT_REPO PRIVATE_STAGE APPROVAL.json AUDITED_PUBLIC_REPO'
    repo=$(cd "$1" && pwd -P)
    local stage approval tip root remote tags rows file release result tag_object
    stage=$(cd "$2" && pwd -P); approval=$3; tap=$(cd "$4" && pwd -P)
    [[ $stage != "$tap" && $stage != "$tap/"* ]] || fail 'private stage must be outside the public tap'
    work=$(mktemp -d "${TMPDIR:-/tmp}/release-publish.XXXXXXXX")
    record_dir=''
    trap 'rm -rf -- "$work"; if [[ -n $record_dir ]]; then rm -f -- "$record_dir/.pending"; rmdir "$record_dir" 2>/dev/null || :; fi' EXIT
    mkdir "$work/empty" "$work/bottles"
    cp "$approval" "$work/approval.json"; approval="$work/approval.json"
    tag="v$(jq -er '.version' "$stage/verified/verification.json")"; product_names
    if [[ $required == true ]]; then bash "$control" private "$stage"; fi
    cp "$stage/verified/$stem.json" "$work/bottles/"
    cp "$stage/verified/$bottle" "$work/bottles/$stem.tar.gz"
    verified="$work/verified"; assets="$work/assets"
    tip=$(git -C "$tap" rev-parse HEAD)
    bash "$repo/scripts/deliver.sh" "$tag" "$stage/verified" "$work/bottles" "$stage/verified/acceptance.json" "$verified" \
        --recheck-published "$tip"
    make_assets "$assets" "$verified"
    diff -qr "$assets" "$stage/assets" || fail 'reviewed assets have changed'
    cmp "$verified/$product.rb" "$stage/verified/$product.rb" || fail 'reviewed Formula has changed'
    review_subject "$verified" "$assets" > "$work/subject.json"
    jq -e --slurpfile want "$work/subject.json" '.subject==$want[0] and .features_approved==true and .information_approved==true' \
        "$approval" >/dev/null || fail 'feature and information publication approvals must match this release'
    root=$(jq -er .public_root "$approval"); sha "$root"
    release_target=$(jq -er .release_target "$approval"); sha "$release_target"
    [[ $release_target == "$(jq -er .source_commit "$work/subject.json")" ]] || fail 'release target differs from the verified source commit'
    base=$(jq -er .formula_base "$approval"); sha "$base"

    [[ $(git -C "$tap" symbolic-ref --short HEAD) == main && -z $(git -C "$tap" status --porcelain --untracked-files=all) ]] || fail 'use a clean public main checkout'
    remote=$(git -C "$tap" remote get-url origin)
    case "$remote" in "https://github.com/$repository"|"https://github.com/$repository.git"|"git@github.com:$repository.git") ;; *) fail 'incorrect public tap origin';; esac
    [[ $(git -C "$tap" rev-parse --is-shallow-repository) == false ]] || fail 'audit requires the full public history'
    [[ $(git -C "$tap" rev-parse HEAD) == "$tip" ]] || fail 'publication checkout changed during recheck'
    [[ $(git -C "$tap" rev-list --max-parents=0 "$tip") == "$root" ]] || fail 'unapproved tap history'
    git -C "$tap" merge-base --is-ancestor "$release_target" "$base" || fail 'release tag target is outside approved history'
    git -C "$tap" merge-base --is-ancestor "$base" "$tip" || fail 'checkout is outside approved history'
    if [[ $required == true ]]; then
        check_control
        check_history "$tip"
    fi
    if [[ $action == --push-source ]]; then
        [[ $required == true && $tip == "$release_target" && $base == "$tip" &&
           $(git -C "$tap" rev-parse "refs/tags/$tag^{commit}") == "$tip" &&
           $(git -C "$tap" remote get-url --push --all origin) == "$remote" ]] || fail 'unexpected source push'
        check_formula "$tip"
        [[ $same_formula == false ]] || fail 'source must precede the new Formula'
        tag_object=$(git -C "$tap" rev-parse --verify "refs/tags/$tag")
        [[ $(git -C "$tap" rev-parse "$tag_object^{commit}") == "$tip" ]] || fail 'source tag changed'
        check_history "$tag_object"
        check_control
        git -C "$tap" -c push.followTags=false push --atomic --no-follow-tags --recurse-submodules=no origin \
            "$tip:refs/heads/main" "$tag_object:refs/tags/$tag"
        check_product_tag
        return
    fi
    api "$api_root" | jq -e --arg repo "$repository" \
       '.full_name==$repo and .private==false and .fork==false and .default_branch=="main"' >/dev/null || fail 'repository must already be the approved public tap'
    [[ $(remote_head) == "$tip" ]] || fail 'fetch and fast-forward the audited public tap checkout before retrying'
    check_formula "$tip"
    [[ $base == "$tip" || $same_formula == true ]] || fail 'new main requires explicit Formula base review'
    if [[ $required == true ]]; then
        check_product_tag
        anonymous_source "$tag"
        check_control
    fi
    history="$stage/publication-results"
    [[ ! -L $history ]] || fail 'private publication history may not be a symbolic link'
    mkdir -p "$history"
    record_dir=$(mktemp -d "$history/$(date -u +%Y%m%dT%H%M%SZ).XXXXXXXX")
    release=$(release_lookup); tags=$(tags_for_release)
    if [[ $release == '{}' ]]; then
        [[ $same_formula == false && $(jq length <<<"$tags") == 0 ]] || fail 'unbound existing tag or Formula'
        # Creating a release is permitted only if every required preflight passed.
        api "$api_root/immutable-releases" | jq -e '.enabled==true' >/dev/null || fail 'repository release immutability is required'
        before_transfer
        release=$(api "$api_root/releases" -X POST -f tag_name="$release_tag" -f target_commitish="$release_target" \
            -f name="$release_tag" -f body="$notes" -F draft=true -F prerelease=false -f make_latest=false)
    fi
    check_release "$release"
    release_id=$(jq -r .id <<<"$release")
    rows=$(asset_snapshot)
    if [[ $(jq -r .draft <<<"$release") == true ]]; then
        [[ $same_formula == false ]] || fail 'cannot repair a draft behind an active Formula'
        if [[ $(jq length <<<"$tags") != 0 ]]; then check_tag_target "$tags"; fi
        api "$api_root/immutable-releases" | jq -e '.enabled==true' >/dev/null || fail 'enable immutable releases before publishing'
        asset_checks partial "$rows"
        for file in "${expected_names[@]}"; do
            if ! jq -e --arg file "$file" 'any(.[]; .name==$file)' <<<"$rows" >/dev/null; then
                before_transfer
                (cd "$assets" && gh release upload "$release_tag" "$file" --repo "github.com/$repository")
            fi
        done
        release=$(api "$api_root/releases/$release_id")
        check_release "$release"
        [[ $(jq -r .draft <<<"$release") == true ]] || fail 'draft changed during upload'
        asset_checks complete "$(asset_snapshot)"
        # A tag can appear while a large upload is running. Verify the tag
        # before the draft and its automatically generated source assets go live.
        tags=$(tags_for_release)
        if [[ $(jq length <<<"$tags") != 0 ]]; then check_tag_target "$tags"; fi
        [[ $(remote_head) == "$tip" ]] || fail 'tap changed during upload; review before publishing draft'
        before_transfer
        release=$(api "$api_root/releases/$release_id" -X PATCH -F draft=false -f make_latest=true)
    fi
    check_release "$release"
    jq -e '.draft==false and .immutable==true' <<<"$release" >/dev/null || fail 'published release is not immutable'
    tags=$(tags_for_release)
    check_tag_target "$tags"
    asset_checks complete "$(asset_snapshot)"
    # Never promote an existing release again. A retry after publication
    # must see the intended Latest before advancing the Formula.
    if [[ $same_formula == false ]]; then
        api "$api_root/releases/latest" | jq -e --arg tag "$release_tag" --argjson id "$release_id" \
            '.id==$id and .tag_name==$tag' >/dev/null || fail 'Latest does not match the published release'
    fi
    if [[ $required == true ]]; then begin_postcheck; fi
    for file in "${expected_names[@]}"; do
        public_download "https://github.com/$repository/releases/download/$release_tag/$file" "$work/download"
        cmp "$assets/$file" "$work/download" || fail "anonymous download disagrees for $file"
    done
    if [[ $required == true ]]; then
        echo passed > "$result/assets-verified"
        anonymous_source "$release_tag"
        before_transfer
        save_postcheck
    fi
    update_formula "$tip"
    jq -n --slurpfile approval "$approval" --arg result_time "$(date -u +%FT%TZ)" \
       --argjson id "$release_id" --arg url "https://github.com/$repository/releases/tag/$release_tag" \
       --arg path "$recipe" --arg commit "$formula_commit" --arg head "$observed_main" --arg action "$formula_action" '
       {schema_version:1,result:"verified",verified_at:$result_time,subject:$approval[0].subject,
        features_approved:true,information_approved:true,public_root:$approval[0].public_root,
        release_target:$approval[0].release_target,formula_base:$approval[0].formula_base,
        release:{id:$id,url:$url},formula:{path:$path,commit:$commit,observed_main:$head,action:$action},
        anonymous_assets:"passed"}' > "$record_dir/.pending"
    mv "$record_dir/.pending" "$record_dir/result.json"
    echo "Verified public release $release_tag"
    echo "Private record $record_dir/result.json"
    record_dir=''
}
main() {
    case ${1:-} in
        prepare) shift; prepare "$@";;
        --push-source|--publish) action=$1; shift; publish "$@";;
        *) fail 'use prepare for local review or --push-source / --publish with explicit release authorization';;
    esac
}
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
