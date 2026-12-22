#!/bin/sh
# Records a meeting from a virtual sound card, with PulseAudio or PipeWire:
#   sh tests/meeting_sound.sh pulseaudio|pipewire <test binary>
# The card plays Czech speech; its monitor is both the microphone and the
# computer sound. CI only: it starts a sound server of its own.
set -eu
server=$1
binary=$2
fixture=$(dirname "$0")/fixtures/czech-48k.wav
work=$(mktemp -d)
export XDG_RUNTIME_DIR="$work" PULSE_SERVER="unix:$work/pulse/native" HOME="$work"
chmod 700 "$work"
pids=
cleanup() {
    for pid in $pids; do kill "$pid" 2>/dev/null || true; done
    rm -rf "$work" || true
}
trap cleanup EXIT
# The ALSA default device, which the microphone uses, goes to the server.
printf 'pcm.!default { type pulse }\nctl.!default { type pulse }\n' > "$work/.asoundrc"

case $server in
pulseaudio)
    mkdir -p "$work/pulse"
    pulseaudio -n --exit-idle-time=-1 --disallow-exit \
        -L "module-native-protocol-unix socket=$work/pulse/native" &
    pids="$pids $!"
    ;;
pipewire)
    pipewire & pids="$pids $!"
    sleep 1
    wireplumber & pids="$pids $!"
    pipewire-pulse & pids="$pids $!"
    ;;
esac
tries=0
until pactl info > /dev/null 2>&1; do
    tries=$((tries + 1))
    [ "$tries" -lt 50 ] || { echo "no sound server"; exit 1; }
    sleep 0.2
done
pactl load-module module-null-sink sink_name=hlas
sleep 1
pactl set-default-sink hlas
pactl set-default-source hlas.monitor
pactl info
(while paplay "$fixture"; do :; done) & pids="$pids $!"
sleep 1
"$binary" live --ignored --nocapture --test-threads=1 app::meeting
