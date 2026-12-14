#!/bin/sh
# A Vulkan-linked executable cannot start at all without the system loader.
# Probe without user arguments (especially activation links), then exec once.
set -eu
bin=$(dirname "$(readlink -f "$0")")/../lib/hlas
# IPC clients do not run inference. A cold --toggle also starts the desktop,
# so keep normal GPU selection on that first launch.
case "${1:-}" in
    --cancel|--recover|--version|--help|--download-model|--set-key|--clear-key)
        exec "$bin/hlas-cpu" "$@" ;;
    --toggle)
        case "${XDG_RUNTIME_DIR:-}" in
            /*) socket="$XDG_RUNTIME_DIR/hlas/hlas.sock" ;;
            *) socket="/tmp/hlas-$(id -u)/hlas.sock" ;;
        esac
        if [ -S "$socket" ]; then exec "$bin/hlas-cpu" "$@"; fi ;;
esac
if [ "${HLAS_CPU_ONLY:-0}" != 1 ]; then
    for device in /dev/dri/renderD* /dev/nvidia[0-9]*; do
        if [ -r "$device" ] && [ -w "$device" ]; then
            # One probe enumerates every device, including multi-GPU systems.
            if timeout 4 "$bin/hlas-vulkan" --probe-gpu >/dev/null 2>&1; then
                exec "$bin/hlas-vulkan" "$@"
            fi
            break
        fi
    done
fi
exec "$bin/hlas-cpu" "$@"
