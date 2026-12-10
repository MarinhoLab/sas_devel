#!/usr/bin/env bash
# Gate on `colcon test-result`: fail on any test failure AND when fewer
# than MIN tests were collected.
#
# `colcon test-result` exits 0 when it finds no junit files at all
# (ament_python writes them under src/, ament_cmake under build/), so a
# deleted/renamed suite, or a result base pointing at the wrong build
# space, would otherwise pass vacuously.
#
# Usage:
#   scripts/check_test_results.sh MIN [LABEL] [-- COLCON_TEST_RESULT_ARGS...]
#     MIN    minimum number of collected tests
#     LABEL  short name used in error messages (default: "tests")
#   Anything after `--` is passed to `colcon test-result`, e.g.
#     scripts/check_test_results.sh 10 sanitized-cpp -- --test-result-base build_san
#
# Run it from the colcon workspace root (where build/ lives).
#
# Exit codes:
#   0  all collected tests passed and at least MIN were collected
#   1  test failures/errors, or fewer than MIN tests collected
#   2  usage error

set -uo pipefail

die() { echo "ERROR: $*" >&2; exit 2; }

[ $# -ge 1 ] || die "usage: $0 MIN [LABEL] [-- COLCON_TEST_RESULT_ARGS...]"
MIN="$1"; shift
case "$MIN" in ''|*[!0-9]*) die "MIN must be a non-negative integer, got '$MIN'";; esac
LABEL="tests"
if [ $# -ge 1 ] && [ "$1" != "--" ]; then LABEL="$1"; shift; fi
[ $# -ge 1 ] && [ "$1" = "--" ] && shift

summary_file="$(mktemp)"
trap 'rm -f "$summary_file"' EXIT

colcon test-result --verbose "$@" | tee "$summary_file"
status=${PIPESTATUS[0]}

# "Summary: 42 tests, 0 errors, 0 failures, 0 skipped"
count="$(sed -nE 's/^Summary: ([0-9]+) tests?.*/\1/p' "$summary_file" | tail -n 1)"
count="${count:-0}"

if [ "$status" -ne 0 ]; then
    echo "::error::colcon test-result reported failures ($LABEL)"
    exit 1
fi
if [ "$count" -lt "$MIN" ]; then
    echo "::error::expected at least $MIN collected tests ($LABEL), found $count"
    exit 1
fi
echo "OK: $count collected tests ($LABEL), floor $MIN"
