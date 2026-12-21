#!/bin/sh
# Exercise the packaged dispatcher without requiring a GPU on CI.
set -eu
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export XDG_RUNTIME_DIR="$root/runtime"
export PROBES="$root/probes"
mkdir -p "$root/bin" "$root/lib/hlas" "$root/dev/dri" "$XDG_RUNTIME_DIR/hlas"
touch "$root/dev/dri/renderD128" "$root/dev/dri/renderD129"
sed "s@/dev/dri/@$root/dev/dri/@g; s@/dev/nvidia@$root/dev/nvidia@g" packaging/linux/launcher.sh > "$root/bin/hlas"
cat > "$root/lib/hlas/hlas-vulkan" <<'GPU'
#!/bin/sh
if [ "$1" = --probe-gpu ]; then
    test "$#" -eq 1 || exit 2
    echo probe >> "$PROBES"
    exit "${FAIL:-0}"
fi
echo "gpu $*"
GPU
printf '%s\n' '#!/bin/sh' 'echo "cpu $*"' > "$root/lib/hlas/hlas-cpu"
chmod +x "$root/bin/hlas" "$root/lib/hlas/"*
run="$root/bin/hlas"
test "$(FAIL=1 "$run" --transcribe test.wav)" = 'cpu --transcribe test.wav'
test "$(wc -l < "$PROBES")" -eq 1
test "$("$run" --toggle)" = 'gpu --toggle'
test "$(wc -l < "$PROBES")" -eq 2
python3 -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$XDG_RUNTIME_DIR/hlas/hlas.sock"
for flag in --toggle --cancel --recover --help --version; do
    test "$("$run" "$flag")" = "cpu $flag"
done
test "$(HLAS_CPU_ONLY=1 "$run" --transcribe test.wav)" = 'cpu --transcribe test.wav'
test "$(wc -l < "$PROBES")" -eq 2
