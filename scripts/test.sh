#!/usr/bin/env bash
# SmartArmStack test driver: colcon test gates for the packages with
# maintained in-process test suites, plain and under ASan + UBSan.
#
# Usage:
#   scripts/test.sh [MODE]
#     MODE: all (default) | unit | san
#       unit  colcon test over the regular build (build/, install/), which
#             must already exist (`colcon build` first).
#       san   builds the same packages again into separate build_san/ and
#             install_san/ spaces with -fsanitize=address,undefined (Debug,
#             -O1 -g), then runs their tests with leak checks on and UBSan
#             halting on the first finding, so a report fails the test
#             binary instead of only printing it. The regular build/ and its
#             compile database (clang-tidy) are left untouched.
#       all   unit, then san.
#
# Run it with ROS sourced (`source /opt/ros/jazzy/setup.bash`), e.g. in the
# ROS docker image. The workspace overlay (install/setup.bash) is sourced
# here.
#
# Only the packages with in-process suites are tested; the others
# (sas_conversions, brov2, coppeliasim, ur_control_template) still carry
# hardware/bring-up gtests that fail without a robot.
#
# Environment overrides:
#   WS              colcon workspace root (default: <ROOT>/ros2_ws, the
#                   current directory if it has an install/ space)
#   PACKAGES        space-separated packages to test (default: see below)
#   MIN_TESTS       collected-test floor for the unit pass and for the
#                   default-base result of the san pass (default: 20)
#   MIN_SAN_CPP_TESTS  collected-test floor for the build_san/ results
#                   (default: 10)
#
# Exit codes:
#   0  all gates passed
#   1  a build, a test or a collected-test floor failed
#   2  usage/environment error

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$SCRIPT_DIR")"
MODE="${1:-all}"
CHECK="$SCRIPT_DIR/check_test_results.sh"

die() { echo "ERROR: $*" >&2; exit 2; }

case "$MODE" in all|unit|san) ;; *) die "unknown MODE '$MODE' (use: all|unit|san)";; esac

DEFAULT_PACKAGES="sas_common sas_robot_driver sas_datalogger sas_force_sensor sas_force_sensor_bota"
read -r -a PKGS <<< "${PACKAGES:-$DEFAULT_PACKAGES}"
MIN_TESTS="${MIN_TESTS:-20}"
MIN_SAN_CPP_TESTS="${MIN_SAN_CPP_TESTS:-10}"

if [ -z "${WS:-}" ]; then
    if [ -d "$PWD/install" ]; then WS="$PWD"; else WS="$ROOT/ros2_ws"; fi
fi
[ -d "$WS/install" ] || die "no install/ space in $WS (run colcon build first, or set WS=<workspace>)"
command -v colcon >/dev/null 2>&1 || die "colcon not found (source /opt/ros/<distro>/setup.bash first)"
cd "$WS" || die "cannot cd to $WS"

# ROS setup scripts read unset variables; relax nounset while sourcing.
source_overlay() {
    [ -f "$1" ] || die "missing $1"
    set +u
    # shellcheck disable=SC1090
    source "$1"
    set -u
}

SAN_FLAGS="-fsanitize=address,undefined"

test_unit() {
    echo "=== unit tests (build/) ==="
    source_overlay "$WS/install/setup.bash"
    colcon test --packages-select "${PKGS[@]}" || return 1
    "$CHECK" "$MIN_TESTS" unit
}

test_san() {
    echo "=== ASan + UBSan tests (build_san/) ==="
    # Subshell: the sanitized overlay must not leak into a later mode.
    (
        source_overlay "$WS/install/setup.bash"
        colcon build --build-base build_san --install-base install_san \
            --packages-select "${PKGS[@]}" \
            --cmake-args -DCMAKE_BUILD_TYPE=Debug \
                -DCMAKE_CXX_FLAGS="$SAN_FLAGS -fno-omit-frame-pointer -O1 -g" \
                -DCMAKE_EXE_LINKER_FLAGS="$SAN_FLAGS" \
                -DCMAKE_SHARED_LINKER_FLAGS="$SAN_FLAGS" || exit 1
        source_overlay "$WS/install_san/setup.bash"
        ASAN_OPTIONS=detect_leaks=1 \
        UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1 \
            colcon test --build-base build_san --packages-select "${PKGS[@]}" || exit 1
        # The default result base (build/) only holds the plain pass; the
        # sanitized junits live under build_san/ and need their own base.
        # The ament_python (bota) junit lands under src/ regardless, so the
        # default-base check is kept to catch its (pure-python) failures.
        "$CHECK" "$MIN_TESTS" sanitized || exit 1
        "$CHECK" "$MIN_SAN_CPP_TESTS" sanitized-cpp -- --test-result-base build_san || exit 1
    )
}

FAIL=0
case "$MODE" in
    unit) test_unit || FAIL=1 ;;
    san)  test_san  || FAIL=1 ;;
    all)  test_unit || FAIL=1; test_san || FAIL=1 ;;
esac
exit "$FAIL"
