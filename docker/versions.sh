#!/usr/bin/env bash
# Print the version build args for docker/Dockerfile as shell exports.
#
# The docker build context carries no .git (Dockerfile.dockerignore), so
# neither sas_cpp's tools/version.sh nor sas_py's setuptools-git-versioning
# can see any history inside the image. Compute them here, on the host, and
# hand them in as build args:
#
#   eval "$(docker/versions.sh)" && (cd docker && docker compose build)
#
#   SAS_CPP_NN      commit count of sas_cpp (the NNNN in its YY.MM.NNNN deb
#                   version; YY.MM is the build date, see tools/version.sh)
#   SAS_PY_VERSION  sas_py's setuptools-git-versioning result: the latest
#                   tag, plus ".<commits since it>" when HEAD is not on it
#                   (dev_template "{tag}.{ccount}" in sas_py/pyproject.toml)
#
# Needs full history and tags in both submodules (a shallow checkout, e.g.
# actions/checkout's default depth 1, has neither): it fails instead of
# printing a placeholder.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

die() { echo "ERROR: $*" >&2; exit 1; }

for sub in sas_cpp sas_py; do
    git -C "$ROOT/$sub" rev-parse --git-dir >/dev/null 2>&1 \
        || die "$sub is not a git checkout (git submodule update --init)"
    [ "$(git -C "$ROOT/$sub" rev-parse --is-shallow-repository)" = false ] \
        || die "$sub is a shallow clone (git -C $sub fetch --unshallow --tags)"
done

cpp_nn="$(git -C "$ROOT/sas_cpp" rev-list --count HEAD)"

py_tag="$(git -C "$ROOT/sas_py" describe --tags --abbrev=0 2>/dev/null)" \
    || die "sas_py has no reachable tag (git -C sas_py fetch --tags)"
py_count="$(git -C "$ROOT/sas_py" rev-list --count "$py_tag"..HEAD)"
if [ "$py_count" -eq 0 ]; then
    py_version="$py_tag"
else
    py_version="$py_tag.$py_count"
fi

printf 'export SAS_CPP_NN=%s\n' "$cpp_nn"
printf 'export SAS_PY_VERSION=%s\n' "$py_version"
