#!/bin/bash
# Inputs are the reviewed paths relative to the supplied package root.
set -euo pipefail
archive=${1:?new archive}
tree=${2:?archive root}
shift 2
[[ $# -gt 0 && ! -e $archive && ! -L $archive ]] || exit 2
export COPYFILE_DISABLE=1
# USTAR has no xattr, ACL or arbitrary extended header. gzip -n omits the
# original name and time. All entries use service-neutral ownership.
LC_ALL=C /usr/bin/tar --format=ustar --uid 0 --gid 0 --uname root --gname wheel \
  -cf - -C "$tree" "$@" | /usr/bin/gzip -n > "$archive"
