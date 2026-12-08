# Shell functions for running build steps and test suites so that every
# suite runs and reports, whatever failed before it (sourced by
# tools/run-tests.sh, and by tools/test-suite-runner.sh with stub commands).
#
#   build_step NAME CMD...        runs CMD once; NAME failed if it exits nonzero
#   run_suite NAME "DEPS" CMD...  runs CMD unless a build step in DEPS failed,
#                                 in which case NAME is skipped, naming the step
#   suite_summary                 prints one line per suite (passed, failed or
#                                 skipped) and returns 1 if any failed or was
#                                 skipped, else 0
# Each suite's own output goes straight through.

_failed_steps=''
_summary=''
_status=0

_summary_line() {
	_summary="$_summary$1
"
}

build_step() {
	name=$1
	shift
	echo "== build $name"
	if "$@"; then
		:
	else
		echo "== build $name failed" >&2
		_failed_steps="$_failed_steps $name"
		_status=1
	fi
}

run_suite() {
	name=$1
	deps=$2
	shift 2
	missing=''
	for d in $deps; do
		case " $_failed_steps " in
		*" $d "*) missing="$missing $d" ;;
		esac
	done
	if [ -n "$missing" ]; then
		echo "== skip $name: build step${missing# } failed"
		_summary_line "skipped  $name (build step failed:$missing)"
		_status=1
		return 0
	fi
	echo "== suite $name"
	if "$@"; then
		_summary_line "passed   $name"
	else
		_summary_line "failed   $name"
		_status=1
	fi
}

suite_summary() {
	echo
	echo "== Test summary"
	printf '%s' "$_summary"
	if [ "$_status" -eq 0 ]; then
		echo "== all suites passed"
	else
		echo "== some suites failed or were skipped"
	fi
	return "$_status"
}
