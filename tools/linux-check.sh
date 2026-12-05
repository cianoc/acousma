#!/usr/bin/env bash
# Headless Linux check, for an Ubuntu 24.04 machine with the toolchain
# installed (see README.md, Linux prerequisites):
#   1. make && make test
#   2. start PulseAudio with a null sink (no sound card needed)
#   3. make test-realtime (miniaudio picks PulseAudio; the tests check the
#      clock and that no LATE notifications arrive; there is nothing to hear)
# Prints LINUX CHECK PASSED, or the failing step and exits nonzero.
# Run from anywhere; it works in the repository that contains it.

set -u
cd "$(dirname "$0")/.." || exit 1

fail() {
	echo "LINUX CHECK FAILED: $1" >&2
	exit 1
}

echo "== step 1: make && make test"
make || fail "make"
make test || fail "make test"

echo "== step 2: PulseAudio with a null sink"
command -v pulseaudio >/dev/null || fail "pulseaudio not installed (apt-get install pulseaudio pulseaudio-utils)"
command -v pactl >/dev/null || fail "pactl not installed (apt-get install pulseaudio-utils)"
pulseaudio --start --exit-idle-time=-1 || fail "pulseaudio --start"
if ! pactl list short sinks | grep -q 'acousma_null'; then
	pactl load-module module-null-sink sink_name=acousma_null || fail "pactl load-module module-null-sink"
fi
pactl set-default-sink acousma_null || fail "pactl set-default-sink acousma_null"
pactl list short sinks

echo "== step 3: make test-realtime"
make test-realtime || fail "make test-realtime"

echo "LINUX CHECK PASSED"
