#!/bin/sh
# A Vulkan-linked executable cannot start at all without the system loader.
# Probe without user arguments (especially activation links), then exec once.
set -eu
bin=$(dirname "$(readlink -f "$0")")/../lib/hlas
if [ "${HLAS_CPU_ONLY:-0}" != 1 ]; then
    for device in /dev/dri/renderD* /dev/nvidia[0-9]*; do
        if [ -r "$device" ] && [ -w "$device" ] && timeout 4 "$bin/hlas-vulkan" --probe-gpu >/dev/null 2>&1; then
            exec "$bin/hlas-vulkan" "$@"
        fi
    done
fi
exec "$bin/hlas-cpu" "$@"
