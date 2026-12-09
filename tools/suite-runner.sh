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

# Their variables are prefixed _rs_ (POSIX sh has no local), so that a suite
# command written as a shell function does not overwrite them by accident.

build_step() {
	_rs_name=$1
	shift
	echo "== build $_rs_name"
	if "$@"; then
		:
	else
		echo "== build $_rs_name failed" >&2
		_failed_steps="$_failed_steps $_rs_name"
		_status=1
	fi
}

run_suite() {
	_rs_name=$1
	_rs_deps=$2
	shift 2
	_rs_missing=''
	for _rs_d in $_rs_deps; do
		case " $_failed_steps " in
		*" $_rs_d "*) _rs_missing="$_rs_missing $_rs_d" ;;
		esac
	done
	if [ -n "$_rs_missing" ]; then
		case "$_rs_missing" in
		' '*' '*) _rs_steps='build steps' ;;
		*) _rs_steps='build step' ;;
		esac
		echo "== skip $_rs_name: $_rs_steps failed:$_rs_missing"
		_summary_line "skipped  $_rs_name ($_rs_steps failed:$_rs_missing)"
		_status=1
		return 0
	fi
	echo "== suite $_rs_name"
	if "$@"; then
		_summary_line "passed   $_rs_name"
	else
		_summary_line "failed   $_rs_name"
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
