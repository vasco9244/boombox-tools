#!/bin/bash
# Shared by the audit and by pre-acceptance receipt minimization.
# Caller supplies project, product, version and a private scratch directory.
public_members() {
    local archive=$1 mode=$2 prefix path
    local list="$scratch/entries" expected="$scratch/expected"
    LC_ALL=C /usr/bin/tar -tf "$archive" > "$list"
    # Include directories, enforce closed membership and reject duplicates.
    {
        if [[ $mode == bottle ]]; then
            prefix="$product/$version/"
            printf '%s\n' "${prefix}INSTALL_RECEIPT.json" "${prefix}sbom.spdx.json" "${prefix}.brew/$product.rb"
            while IFS= read -r path; do
                [[ $path != bin/* ]] || printf '%s\n' "$prefix$path"
            done < "$project/packaging/public-files.txt"
            prefix="${prefix}libexec/"
        else
            prefix=''
        fi
        printf '%s\n' "${prefix}manifest.json"
        while IFS= read -r path; do printf '%s\n' "$prefix$path"; done < "$project/packaging/public-files.txt"
    } > "$expected.files"
    awk -v min="$([[ $mode == bottle ]] && echo 2 || echo 1)" '{
        print; p=$0; while (sub(/\/[^\/]+$/, "", p)) {
            if (split(p,components,"/") >= min) print p "/"
        }
    }' "$expected.files" | LC_ALL=C sort -u > "$expected"
    LC_ALL=C sort "$list" > "$list.sorted"
    cmp -s "$expected" "$list.sorted" || { echo 'ERROR Unexpected public archive members' >&2; return 1; }
    LC_ALL=C /usr/bin/tar -tvf "$archive" > "$list.details"
    # Only the installed command links may link, all targets are exact.
    awk -v base="$product/$version/bin/" -v bottle="$mode" '
        {kind=substr($1,1,1); p=$9}
        p ~ /\/$/ {if (kind!="d" || NF!=9) exit 1; next}
        index(p,base)==1 && bottle=="bottle" {
            if (kind!="l" || NF!=11 || $10!="->" || $11!="../libexec/bin/" substr(p,length(base)+1)) exit 1
            next
        }
        kind!="-" || NF!=9 {exit 1}
    ' "$list.details"
}
