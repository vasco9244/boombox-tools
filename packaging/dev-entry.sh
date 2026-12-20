#!/bin/bash
set -eu
script=$(/bin/realpath "$0")
bin="${script%/packaging/*}/build/dev-current/bin"
[[ -x "$bin/${0##*/}" ]] || { echo 'ERROR 開発用パッケージを bash scripts/ci.sh で準備してください' >&2; exit 1; }
exec "$bin/${0##*/}" "$@"
