#!/usr/bin/env bash
# Runs the script tests in a folder (default: the folder holding this runner) and fails when one leaves files
# behind in its private TMPDIR. For each test script, the runner makes a scratch folder with mktemp -d and runs
# the test with TMPDIR set to it, so the test's own mktemp calls land there. After the test ends, a non-empty
# scratch folder is reported (its path and entries), left in place for inspection, and fails the run; an empty
# one is removed with rmdir. A scratch folder the runner cannot list (the test took its permissions away) fails
# the test; the runner gives the owner's permissions back and then treats the folder as above. Every test runs,
# even after one fails, and the runner exits non-zero if any test failed or left files behind, or if the folder
# holds no test. The runner never removes a non-empty scratch folder: interrupted (INT, TERM or HUP), it removes
# the current scratch folder only when it is empty, and exits 128 plus the signal's number.
#
# Usage: .github/scripts/tests/run-script-tests.sh [tests-dir]
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tests_dir="${1:-${script_dir}}"

if [ ! -d "${tests_dir}" ]; then
  echo "scripts-test: not a directory: ${tests_dir}" >&2
  exit 1
fi

scratch=""
on_signal() {
  if [ -n "${scratch}" ]; then
    rmdir -- "${scratch}" 2> /dev/null || true
  fi
  exit "$1"
}
trap 'on_signal 129' HUP
trap 'on_signal 130' INT
trap 'on_signal 143' TERM

failed=""
ran=0
for t in "${tests_dir}"/*-test.sh; do
  [ -e "${t}" ] || continue
  ran=$((ran + 1))
  echo "scripts-test: ${t}"
  scratch="$(mktemp -d)"
  test_failed=0
  TMPDIR="${scratch}" bash "${t}" || test_failed=1
  if ! leftover="$(find "${scratch}" -mindepth 1 -maxdepth 1 -print -quit)"; then
    echo "scripts-test: ${t} made its scratch folder ${scratch} unreadable" >&2
    test_failed=1
    chmod u+rwx -- "${scratch}" || true
    leftover="$(find "${scratch}" -mindepth 1 -maxdepth 1 -print -quit)" || leftover="${scratch}"
  fi
  if [ -n "${leftover}" ]; then
    echo "scripts-test: ${t} left files behind in ${scratch}:" >&2
    { find "${scratch}" -mindepth 1 -maxdepth 1 || true; } | LC_ALL=C sort | sed 's/^/  /' >&2
    test_failed=1
  else
    rmdir -- "${scratch}"
  fi
  scratch=""
  if [ "${test_failed}" -ne 0 ]; then
    failed="${failed} ${t}"
  fi
done

if [ "${ran}" -eq 0 ]; then
  echo "scripts-test: no *-test.sh in ${tests_dir}" >&2
  exit 1
fi

if [ -n "${failed}" ]; then
  echo "scripts-test: failed:${failed}" >&2
  exit 1
fi
