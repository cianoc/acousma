#!/bin/sh
# Checks the SBCL version guard: a fake sbcl that reports another version must
# make `make test-lisp` fail before any test runs, with a message naming both
# versions (older, newer or a suffixed build); one that reports exactly the
# pinned version must pass the guard.
cd "$(dirname "$0")/.." || exit 1
pinned=$(cat tools/sbcl-version)
dir=$(mktemp -d "${TMPDIR:-/tmp}/acousma-fake-sbcl.XXXXXX") || exit 1
trap 'rm -rf "$dir"' EXIT
printf '#!/bin/sh\necho "SBCL 2.2.9.debian"\n' > "$dir/sbcl"
chmod +x "$dir/sbcl"
out=$(make test-lisp SBCL="$dir/sbcl" 2>&1)
status=$?
if [ "$status" -eq 0 ]; then
	echo "test-sbcl-guard: make test-lisp passed with SBCL 2.2.9.debian" >&2
	exit 1
fi
for want in 2.2.9.debian "$pinned" 'SBCL='; do
	case "$out" in
	*"$want"*) ;;
	*) echo "test-sbcl-guard: output does not mention $want:" >&2; echo "$out" >&2; exit 1 ;;
	esac
done
case "$out" in
*"== odin test"*|*"odin build"*) echo "test-sbcl-guard: the guard ran after building:" >&2; echo "$out" >&2; exit 1 ;;
esac
# Newer versions are refused too: the pin is exact, not a minimum.
for other in 2.6.12 2.7.0 "$pinned.debian"; do
	printf '#!/bin/sh\necho "SBCL %s"\n' "$other" > "$dir/sbcl"
	if make check-sbcl SBCL="$dir/sbcl" >/dev/null 2>&1; then
		echo "test-sbcl-guard: the guard accepted SBCL $other (pinned $pinned)" >&2
		exit 1
	fi
done
printf '#!/bin/sh\necho "SBCL %s"\n' "$pinned" > "$dir/sbcl"
if ! make check-sbcl SBCL="$dir/sbcl" >/dev/null 2>&1; then
	echo "test-sbcl-guard: the guard refused the pinned version $pinned" >&2
	exit 1
fi
echo "test-sbcl-guard: ok"
