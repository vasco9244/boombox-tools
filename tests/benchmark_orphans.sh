#!/bin/bash
# Synthetic Music, media and Trash. By default only the working tree is used.
set -euo pipefail
umask 077
usage() {
    echo 'Usage: benchmark_orphans.sh [--check-batch | --baseline REPO SHA | --compare-links [REPO SHA]]' >&2
    exit 2
}
mode=standard
versions=current
if [[ $# != 0 ]]; then
    case "$1" in
        --check-batch) [[ $# == 1 ]] || usage; mode=check ;;
        --baseline) [[ $# == 3 ]] || usage; versions="baseline current" ;;
        --compare-links)
            [[ $# == 1 || $# == 3 ]] || usage
            mode=links
            if [[ $# == 3 ]]; then versions="previous current"; fi ;;
        *) usage ;;
    esac
fi
if [[ $# == 3 ]]; then
    # Compiling an external revision is opt-in. Require a local commit, not a ref.
    [[ -d $2 && $3 =~ ^[0-9a-fA-F]{40}$ ]] || usage
    repo=$(cd -- "$2" && pwd -P)
    base=$3
    export GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1
    [[ $(git -C "$repo" cat-file -t "$base") == commit ]] || usage
fi
cd "$(dirname "$0")/.."
mkdir -p build/tests
work=$(mktemp -d "$PWD/build/tests/orphan-benchmark.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT

for version in $versions; do
    mkdir "$work/$version"
    if [[ $version == current ]]; then
        cp -R src "$work/$version/"
    else
        git -C "$repo" archive "$base" src | tar -xf - -C "$work/$version"
    fi
    src="$work/$version/src"
    # Probe only disposable copies. Count actual identity calls separately
    # from both the index loop and extra mount checks for missing paths.
    sed -i '' '/static func referenceIdentity(_ path:/a\
        Probe.identity(path)
' "$src/orphan_tree.swift"
    sed -i '' -E '
/init\(_ prepared: Prepared, describe:/a\
        Probe.indexes += 1
/for path in prepared.files \{/a\
            Probe.scannedPaths += 1
/init\(path: String, target: DiskKey\?,/a\
            Probe.bindings += 1
/static func capture\(_ path: String,/a\
        Probe.bindings += 1; Probe.lookups += 1
/if (lstat|fstatat)\(/i\
            Probe.linkChecks += 1
/let count = readlink\(|danglingLink = try .*destinationOfSymbolicLink/i\
            Probe.linksRead += 1
' "$src/orphan_diagnosis.swift"
    sed -i '' '/private func write<T: Encodable>(_ record: T) throws {/a\
        let tick = OrphanMetrics.now; defer { Probe.journalMS += OrphanMetrics.now - tick }
' "$src/orphan_trash.swift"
    sources=()
    if [[ -f $src/common/messages.swift ]]; then sources+=("$src/common/messages.swift"); fi
    for source in "$src"/orphan_*.swift; do
        [[ $source == */orphan_main.swift ]] || sources+=("$source")
    done
    flag=HAS_BATCH
    if [[ $version == baseline ]]; then flag=BASELINE; fi
    swiftc -parse-as-library -swift-version 5 -O -target arm64-apple-macosx27.0 \
        -D "$flag" "$src"/common/{music_import,subprocess}.swift "${sources[@]}" \
        tests/benchmark_orphans.swift -o "$work/$version/benchmark"
done

printf 'round\tmode\tunits\tcandidates\tmoved\tloads\trechecks\tqueries\tpasses\trows\tidentities\tindexes\ttotal_s\tmove_s\tjournal_s\tvolume_checks\tbindings\tlink_checks\tlinks_read\n'
if [[ $mode == check ]]; then
    # CI checks the fixed work bound without timing thresholds or Git history.
    "$work/current/benchmark" "$work" "$work/current/src/orphan_snapshot.js" C 1
    echo 'PASS batch uses two snapshots, four playlist passes and two index builds for 1/10/18/22/50/100 units'
    exit
fi
for round in 1 2 3; do
    # Rotate order so one method isn't always first.
    if [[ $versions == "baseline current" ]]; then
        case "$round" in
            1) order="A B C";;
            2) order="B C A";;
            3) order="C A B";;
        esac
    elif [[ $versions == "previous current" ]]; then
        order="before after"
        if [[ $round == 2 ]]; then order="after before"; fi
    elif [[ $mode == links ]]; then
        order=after
    else
        order="B C"
        if [[ $round == 2 ]]; then order="C B"; fi
    fi
    for method in $order; do
        dir="$work/current"
        if [[ $method == A ]]; then dir="$work/baseline"; fi
        if [[ $method == before ]]; then dir="$work/previous"; fi
        "$dir/benchmark" "$work" "$dir/src/orphan_snapshot.js" "$method" "$round"
    done
done
