# Only in the temporary PATH of a test child. The probe blocks until
# receive.swift has seen started and inspect over live stdout.
install_probe() {
    local dir=$1
    mkdir -p "$dir"
    export REAL_PROBE=$(command -v ffprobe)
    cat > "$dir/ffprobe" <<'END'
#!/bin/bash
if mkdir "$TEST_GATE.started" 2>/dev/null; then
    dd if=/dev/zero bs=1024 count=256 >&2 2>/dev/null
    for ((j=0;j<1000;j++)); do [[ ! -f $TEST_GATE ]] || break; sleep 0.01; done
    [[ -f $TEST_GATE ]] || exit 90
fi
exec "$REAL_PROBE" "$@"
END
    chmod +x "$dir/ffprobe"
}
