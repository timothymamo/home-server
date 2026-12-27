#!/usr/bin/env bash
# Checks that bootstrap/requirements-host.txt installs on the host, whose Python is Debian 13's: CPython 3.13 on
# Linux x86_64 with glibc 2.41. bootstrap/bootstrap.sh installs it there with pip's --require-hashes and
# --only-binary :all:, and CI and the VM run another Python (tools/.python-version), so without this a Renovate
# bump could pass every other check and still find no wheel at the host's next bootstrap.
#
# It asks pip, the one in the Ansible tools' own virtual environment (the one make lint finds ansible-lint in),
# to download, for that Python and platform, every file the host would install: wheels only, each matched to a
# pinned hash, every dependency pinned (no --no-deps, as on the host). pip fails when a pinned version has no
# wheel the host can use, when a file's hash is not pinned, or when a dependency is missing from the file.
# Nothing is installed: the wheels go to a temporary directory, removed on exit.
#
# This download from PyPI is the one fetch the script makes, and it needs it: only PyPI's index says which
# wheels a release has. What it fetches is exactly the files the requirements pin by SHA-256. pip runs with
# PyPI's index named, --isolated (which ignores the other PIP_* variables and the user's configuration file,
# but still honours PIP_CONFIG_FILE) and PIP_CONFIG_FILE=/dev/null (set for that reason: with it pip loads no
# configuration file at all, not the global ones, such as /etc/pip.conf, nor the virtual environment's), so no
# pip configuration file or PIP_* variable changes where it fetches from or whether it checks TLS.
#
# Usage, from the repository root:
#   dev/host-wheels.sh [requirements file]   (make check, through make host-wheels-check; the file defaults to
#                                             bootstrap/requirements-host.txt)
set -euo pipefail

readonly requirements="${1:-bootstrap/requirements-host.txt}"

# The host's Python: Debian 13 (trixie) ships CPython 3.13, on glibc 2.41.
readonly python_version="3.13"
readonly abi="cp313"
readonly glibc_minor_max=41

if [ ! -r "${requirements}" ]; then
  echo >&2 "host-wheels: ${requirements} cannot be read"
  exit 1
fi

# pip matches only the platform tags it is given, so every manylinux tag a wheel installable on glibc 2.41 can
# carry: manylinux_2_5 to manylinux_2_41, and their legacy names (manylinux1, manylinux2010, manylinux2014).
# linux_x86_64 is left out: PyPI accepts no such wheel.
platforms=(--platform manylinux1_x86_64 --platform manylinux2010_x86_64 --platform manylinux2014_x86_64)
for minor in $(seq 5 "${glibc_minor_max}"); do
  platforms+=(--platform "manylinux_2_${minor}_x86_64")
done

# The pip of the tools' virtual environment, found from where the ansible-lint on the PATH really is (in the VM
# the PATH holds links to the tools, not their folder).
if ! found="$(command -v ansible-lint)"; then
  echo >&2 "host-wheels: ansible-lint is not installed: this uses the pip of the Ansible tools' environment"
  exit 1
fi
python="$(dirname "$(realpath "${found}")")/python"

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

echo "host-wheels: resolving ${requirements} for CPython ${python_version} on Linux x86_64, wheels only"
if ! PIP_CONFIG_FILE=/dev/null "${python}" -m pip download --isolated --index-url https://pypi.org/simple \
  --quiet --disable-pip-version-check --no-input \
  --python-version "${python_version}" --implementation cp \
  --abi "${abi}" --abi abi3 --abi none "${platforms[@]}" \
  --only-binary :all: --require-hashes -r "${requirements}" -d "${work}"; then
  echo >&2 "host-wheels: ${requirements} does not install on the host's Python ${python_version}" \
    "(a pinned version without a wheel for it, a file whose hash is not pinned, or a missing dependency)"
  exit 1
fi
echo "host-wheels: every package of ${requirements} has a pinned wheel for the host's Python ${python_version}"
