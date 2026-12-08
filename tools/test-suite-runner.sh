#!/bin/sh
# Checks the logic of tools/suite-runner.sh (the runner behind `make test`)
# with stub build steps and suites: a failing suite does not stop the later
# ones, a failed build step skips only the suites that depend on it, the
# summary lists each suite as passed, failed or skipped, and the exit code is
# nonzero exactly when a suite failed or was skipped.
cd "$(dirname "$0")/.." || exit 1
fail() { echo "test-suite-runner: $1" >&2; echo "$out" >&2; exit 1; }

out=$( (
	. tools/suite-runner.sh
	build_step good true
	build_step bad false
	run_suite first '' false
	run_suite second '' sh -c 'echo second-ran'
	run_suite needs-bad 'good bad' sh -c 'echo needs-bad-ran'
	run_suite needs-good 'good' sh -c 'echo needs-good-ran'
	suite_summary
) 2>&1 )
status=$?
[ "$status" -ne 0 ] || fail "exit code 0 with a failed suite and a failed build"
for want in second-ran needs-good-ran \
	'failed   first' 'passed   second' 'skipped  needs-bad (build step failed: bad)' 'passed   needs-good'; do
	case "$out" in
	*"$want"*) ;;
	*) fail "output does not contain '$want':" ;;
	esac
done
case "$out" in
*needs-bad-ran*) fail "a suite ran although its build step failed:" ;;
esac
# The summary comes last, after every suite's output.
case "$out" in
*"== Test summary"*second-ran*) fail "the summary came before a later suite ran:" ;;
esac

# Only a failed suite: nonzero, and the later suite still ran.
out=$( (
	. tools/suite-runner.sh
	run_suite first '' false
	run_suite second '' sh -c 'echo second-ran'
	suite_summary
) 2>&1 )
[ $? -ne 0 ] || fail "exit code 0 with a failed suite"
case "$out" in *second-ran*) ;; *) fail "the second suite did not run:" ;; esac

# Only a failed build: its suite skipped, nonzero.
out=$( (
	. tools/suite-runner.sh
	build_step bad false
	run_suite needs-bad 'bad' true
	suite_summary
) 2>&1 )
[ $? -ne 0 ] || fail "exit code 0 with a suite skipped by a failed build"

# Everything passes: zero.
out=$( (
	. tools/suite-runner.sh
	build_step good true
	run_suite one 'good' true
	run_suite two '' true
	suite_summary
) 2>&1 )
[ $? -eq 0 ] || fail "exit code nonzero although every suite passed:"
case "$out" in *'passed   one'*'passed   two'*) ;; *) fail "summary does not list both passes:" ;; esac
echo "test-suite-runner: ok"
