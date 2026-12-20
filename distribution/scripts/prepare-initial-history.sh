#!/bin/bash
# Create an independent local checkout for the first public release.
# No remotes, tags, source refs, or untracked files are copied.
set -euo pipefail
umask 077
[[ $# == 1 && $1 == /* ]] || { echo 'Usage: prepare-initial-history.sh NEW_ABSOLUTE_DIRECTORY' >&2; exit 2; }
dest=$1
cd "$(dirname "$0")/../.."
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_NO_REPLACE_OBJECTS=1
sha=$(git rev-parse --verify HEAD)
tree=$(git rev-parse "$sha^{tree}")
version=$(git show "$sha:VERSION")
[[ $version == 1.0.1 && -z $(git status --porcelain) && -z $(git ls-tree "$sha" -- Formula) ]] || {
    echo 'ERROR Expected a clean checkout of the initial 1.0.1 candidate without Formula' >&2
    exit 1
}
# Use a project identity and the source timestamp so the result is reproducible.
export GIT_AUTHOR_NAME='Boombox Tools' GIT_COMMITTER_NAME='Boombox Tools'
export GIT_AUTHOR_EMAIL='vasco9244@users.noreply.github.com' GIT_COMMITTER_EMAIL='vasco9244@users.noreply.github.com'
stamp=$(git show -s --format=%ct "$sha")
export GIT_AUTHOR_DATE="@$stamp +0000" GIT_COMMITTER_DATE="@$stamp +0000"
mkdir "$dest"
git -C "$dest" init -q --template= -b main
git archive --format=tar "$tree" | tar -xf - -C "$dest"
cd "$dest"
git add -f --all
[[ $(git write-tree) == "$tree" ]] || { echo 'ERROR Exported files differ from the source tree' >&2; exit 1; }
git commit -qm "Boombox Tools $version"
[[ $(git rev-parse 'HEAD^{tree}') == "$tree" && $(git rev-list --all --count) == 1 &&
   $(git for-each-ref --format='%(refname)') == refs/heads/main && -z $(git remote) && -z $(git status --porcelain) ]]
git fsck --full --strict
printf 'PASS main %s tree %s\n' "$(git rev-parse HEAD)" "$tree"
