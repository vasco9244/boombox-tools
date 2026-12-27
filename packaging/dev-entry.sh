#!/bin/bash
set -eu
script=$(/bin/realpath "$0")
bin="${script%/packaging/*}/build/dev-current/bin"
[[ -x "$bin/${0##*/}" ]] || { echo 'ERROR Build the development package with bash scripts/ci.sh.' >&2; exit 1; }
exec "$bin/${0##*/}" "$@"
