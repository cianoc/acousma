#!/usr/bin/env bash
# Headless Linux check, for an Ubuntu 24.04 machine with the toolchain
# installed (see README.md, Linux prerequisites):
#   1. make && make test
#   2. start PulseAudio with a null sink (no sound card needed)
#   3. make test-realtime (miniaudio picks PulseAudio; the tests check the
#      clock and that no LATE notifications arrive; there is nothing to hear),
#      then checks the engine's startup lines: each names device "Null
#      Output" on backend PulseAudio with a nonzero rate and period, and the
#      engine printed no warning
# Prints LINUX CHECK PASSED, or the failing step and exits nonzero. The
# default PulseAudio sink is restored on exit.
# Run from anywhere; it works in the repository that contains it.

set -u
cd "$(dirname "$0")/.." || exit 1

fail() {
	echo "LINUX CHECK FAILED: $1" >&2
	exit 1
}

echo "== step 1: make && make test (SBCL pinned to $(cat tools/sbcl-version) by tools/sbcl-version; pass SBCL=/path/to/sbcl if it is not on PATH)"
make check-sbcl || fail "SBCL version"
make || fail "make"
make test || fail "make test"

echo "== step 2: PulseAudio with a null sink"
command -v pulseaudio >/dev/null || fail "pulseaudio not installed (apt-get install pulseaudio pulseaudio-utils)"
command -v pactl >/dev/null || fail "pactl not installed (apt-get install pulseaudio-utils)"
pulseaudio --start --exit-idle-time=-1 || fail "pulseaudio --start"
if ! pactl list short sinks | grep -q 'acousma_null'; then
	pactl load-module module-null-sink sink_name=acousma_null || fail "pactl load-module module-null-sink"
fi
original_sink=$(pactl info | sed -n 's/^Default Sink: //p')
restore_sink() {
	if [ -n "$original_sink" ] && [ "$original_sink" != acousma_null ]; then
		pactl set-default-sink "$original_sink" && echo "== restored the default sink $original_sink"
	fi
}
trap restore_sink EXIT
pactl set-default-sink acousma_null || fail "pactl set-default-sink acousma_null"
pactl list short sinks

echo "== step 3: make test-realtime"
log=$(mktemp "${TMPDIR:-/tmp}/acousma-linux-check.XXXXXX") || fail "mktemp"
make test-realtime 2>&1 | tee "$log"
status=${PIPESTATUS[0]}
[ "$status" -eq 0 ] || fail "make test-realtime"

echo "== step 3: the engine's startup lines"
startup=$(grep 'miniaudio: device ' "$log")
[ -n "$startup" ] || fail "no engine startup line (miniaudio: device ...) in the test-realtime output"
echo "$startup"
while IFS= read -r line; do
	case "$line" in
	*'device "Null Output" (backend PulseAudio)'*) ;;
	*) fail "startup line does not name device \"Null Output\" on backend PulseAudio: $line" ;;
	esac
	echo "$line" | grep -Eq '\), [1-9][0-9]* Hz, ' || fail "startup line has no nonzero sample rate: $line"
	echo "$line" | grep -Eq 'period [1-9][0-9]* frames x [1-9][0-9]* periods' || fail "startup line has no nonzero period: $line"
done <<EOF_STARTUP
$startup
EOF_STARTUP
# The engine's warnings start "warning: " (engine/driver/miniaudio.odin).
if grep 'warning: ' "$log"; then
	fail "the engine printed warnings (above)"
fi
rm -f "$log"

echo "LINUX CHECK PASSED"
