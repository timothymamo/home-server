#!/usr/bin/env bash
# Runs the script tests in a folder (default: the folder holding this runner) and fails when one leaves files
# behind in its private TMPDIR. For each test script, the runner makes a scratch folder with mktemp -d and runs
# the test with TMPDIR set to it, so the test's own mktemp calls land there. After the test ends, a non-empty
# scratch folder is reported (its path and entries), left in place for inspection, and fails the run; an empty
# one is removed with rmdir. Every test runs, even after one fails, and the runner exits non-zero if any test
# failed or left files behind. The runner never removes a non-empty scratch folder.
#
# Usage: .github/scripts/tests/run-script-tests.sh [tests-dir]
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tests_dir="${1:-${script_dir}}"

if [ ! -d "${tests_dir}" ]; then
  echo "scripts-test: not a directory: ${tests_dir}" >&2
  exit 1
fi

failed=""
for t in "${tests_dir}"/*-test.sh; do
  [ -e "${t}" ] || continue
  echo "scripts-test: ${t}"
  scratch="$(mktemp -d)"
  test_failed=0
  TMPDIR="${scratch}" bash "${t}" || test_failed=1
  leftover="$(find "${scratch}" -mindepth 1 -maxdepth 1 -print -quit)"
  if [ -n "${leftover}" ]; then
    echo "scripts-test: ${t} left files behind in ${scratch}:" >&2
    find "${scratch}" -mindepth 1 -maxdepth 1 | LC_ALL=C sort | sed 's/^/  /' >&2
    test_failed=1
  else
    rmdir "${scratch}"
  fi
  if [ "${test_failed}" -ne 0 ]; then
    failed="${failed} ${t}"
  fi
done

if [ -n "${failed}" ]; then
  echo "scripts-test: failed:${failed}" >&2
  exit 1
fi
