#!/usr/bin/env bash
# SmartArmStack test driver: colcon test gates for all packages with tests,
# plain and under ASan + UBSan.
#
# Usage:
#   scripts/test.sh [MODE]
#     MODE: all (default) | unit | san
#       unit  colcon test over the regular build (build/, install/), which
#             must already exist (`colcon build` first).
#       san   builds the same packages again into separate build_san/ and
#             install_san/ spaces with -fsanitize=address,undefined (Debug,
#             -O1 -g), then runs their tests. A report fails the test. The
#             regular build/ and its compile database (clang-tidy) are left
#             untouched.
#       all   unit, then san.
#
# Run it with ROS sourced (`source /opt/ros/jazzy/setup.bash`), e.g. in the
# ROS docker image. The workspace overlay (install/setup.bash) is sourced
# here.
#
# The tests need no robot, sensor or display: what they need, they simulate.
#
# Environment overrides:
#   WS              colcon workspace root (default: <ROOT>/ros2_ws, the
#                   current directory if it has an install/ space)
#   PACKAGES        space-separated packages to test (default: all with a
#                   test/ folder; san leaves out sas_robot_driver_ur, which
#                   takes longer than all the others together)
#
# Exit codes:
#   0  all gates passed
#   1  a build or a test failed, or a package had no test results
#   2  usage/environment error

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$SCRIPT_DIR")"
MODE="${1:-all}"
CHECK="$SCRIPT_DIR/check_test_results.sh"

die() { echo "ERROR: $*" >&2; exit 2; }

case "$MODE" in all|unit|san) ;; *) die "unknown MODE '$MODE' (use: all|unit|san)";; esac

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

# Set PKGS to the packages to test, without the ones in the arguments.
select_packages() {
    PKGS=()
    if [ -n "${PACKAGES:-}" ]; then
        read -r -a PKGS <<< "$PACKAGES"
        return
    fi
    local name path
    while read -r name path _; do
        if [ -d "$path/test" ] && [[ " $* " != *" $name "* ]]; then PKGS+=("$name"); fi
    done < <(colcon list --base-paths src)
    [ "${#PKGS[@]}" -gt 0 ] || die "no package with a test/ folder in $WS/src"
}

# Fail on failed tests, and on a package without results: colcon does not
# complain when the tests of a package have vanished.
check_results() {
    local base="$1" package failed=0
    for package in "${PKGS[@]}"; do
        "$CHECK" 1 "$package in $base/" -- --test-result-base "$base/$package" || failed=1
    done
    return "$failed"
}

# One package after the other, because some tests start a simulator and all of
# them wait for messages.
run_tests() { colcon test --executor sequential "$@"; }

test_unit() {
    echo "=== unit tests (build/) ==="
    source_overlay "$WS/install/setup.bash"
    select_packages
    run_tests --packages-select "${PKGS[@]}" || return 1
    check_results build
}

test_san() {
    echo "=== ASan + UBSan tests (build_san/) ==="
    # Subshell: the sanitized overlay must not leak into a later mode.
    (
        source_overlay "$WS/install/setup.bash"
        select_packages sas_robot_driver_ur
        spaces=(--build-base build_san --install-base install_san)
        flags="-fsanitize=address,undefined"
        # EIGEN_MALLOC_ALREADY_ALIGNED: under ASan, Eigen would put its own
        # header in front of matrices. The installed libraries (sas_cpp, DQ
        # Robotics) have no such header, so freeing their matrices would fail.
        colcon build "${spaces[@]}" --packages-select "${PKGS[@]}" \
            --cmake-args -DCMAKE_BUILD_TYPE=Debug \
                -DCMAKE_CXX_FLAGS="$flags -fno-omit-frame-pointer -O1 -g -DEIGEN_MALLOC_ALREADY_ALIGNED=1" \
                -DCMAKE_EXE_LINKER_FLAGS="$flags" \
                -DCMAKE_SHARED_LINKER_FLAGS="$flags" || exit 1
        source_overlay "$WS/install_san/setup.bash"
        export UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1

        # The C++ tests, with leak checks. --ctest-args means nothing to the
        # ament_python packages, which have no C++ tests anyway.
        mapfile -t cmake_packages < <(colcon list --base-paths src --packages-select "${PKGS[@]}" \
            | awk '/\(ros\.ament_cmake\)/ {print $1}')
        ASAN_OPTIONS=detect_leaks=1 \
            run_tests "${spaces[@]}" --packages-select "${cmake_packages[@]}" --ctest-args -LE pytest || exit 1

        # The Python tests. Python itself is not sanitized, so it has to load
        # ASan before anything else, and what it does not free is no leak of
        # ours. (libstdc++: otherwise ASan does not find the exceptions.)
        LD_PRELOAD="$(gcc -print-file-name=libasan.so) $(gcc -print-file-name=libstdc++.so)" \
        ASAN_OPTIONS=detect_leaks=0 \
            run_tests "${spaces[@]}" --packages-select "${PKGS[@]}" --ctest-args -L pytest || exit 1
        check_results build_san
    )
}

FAIL=0
case "$MODE" in
    unit) test_unit || FAIL=1 ;;
    san)  test_san  || FAIL=1 ;;
    all)  test_unit || FAIL=1; test_san || FAIL=1 ;;
esac
exit "$FAIL"
