#!/usr/bin/env bash
# Tests for .github/scripts/tests/run-script-tests.sh: runs the runner on a fixture folder of fake test scripts
# in a mktemp -d directory (never committed) and checks its exit status and messages. Each case gives the
# runner its own TMPDIR under the fixture scratch tree, so every private scratch folder the runner leaves in
# place for inspection is removed with the fixture tree when the test ends.
#
# Usage: .github/scripts/tests/run-script-tests-test.sh
# Prints one line per case (PASS <name> or FAIL <name>: <why>) and exits non-zero when any case fails.
set -euo pipefail
export LC_ALL=C

test_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
runner="${test_dir}/run-script-tests.sh"
work="$(mktemp -d)"
# Remove the scratch folder however the script ends; a signal exits through the EXIT trap too.
trap 'rm -rf -- "${work}"' EXIT
trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM

passed=0
failed=0

record() {
  local name="$1" ok="$2" detail="${3-}"
  detail="${detail//$'\n'/ | }"
  if [ "${ok}" = 1 ]; then
    printf 'PASS %s\n' "${name}"
    passed=$((passed + 1))
  else
    printf 'FAIL %s%s\n' "${name}" "${detail:+: ${detail}}"
    failed=$((failed + 1))
  fi
}

write_test() {
  local path="$1" body="$2"
  printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail' "${body}" > "${path}"
  chmod +x "${path}"
}

run_runner() {
  local fixture="$1" tmp="$2"
  run_rc=0
  if run_out="$(TMPDIR="${tmp}" RUNNER_TEST_MARKER="${marker}" bash "${runner}" "${fixture}" 2>&1)"; then
    run_rc=0
  else
    run_rc=$?
  fi
}

marker="${work}/marker"

# A test that passes and leaves nothing: exit 0, and its empty private scratch folder is removed.
fixture="${work}/pass-clean"
tmp="${work}/tmp/pass-clean"
mkdir -p "${fixture}" "${tmp}"
write_test "${fixture}/pass-test.sh" ':'
run_runner "${fixture}" "${tmp}"
leftover="$(find "${tmp}" -mindepth 1 -print -quit)"
if [ "${run_rc}" -eq 0 ] && [ -z "${leftover}" ]; then
  record pass-clean 1
else
  record pass-clean 0 "exit ${run_rc}, tmp left: ${leftover}, output: ${run_out}"
fi

# A test that passes but leaves a folder in TMPDIR: non-zero, names the test, and leaves its scratch folder.
fixture="${work}/pass-leaves"
tmp="${work}/tmp/pass-leaves"
mkdir -p "${fixture}" "${tmp}"
write_test "${fixture}/pass-leaves-folder-test.sh" 'mktemp -d >/dev/null'
run_runner "${fixture}" "${tmp}"
leftover="$(find "${tmp}" -mindepth 1 -maxdepth 1 -type d -print -quit)"
if [ "${run_rc}" -ne 0 ] &&
  [[ "${run_out}" == *"pass-leaves-folder-test.sh left files behind"* ]] &&
  [ -n "${leftover}" ]; then
  record pass-leaves-folder 1
else
  record pass-leaves-folder 0 "exit ${run_rc}, tmp dir: ${leftover}, output: ${run_out}"
fi

# A test that fails and leaves nothing: non-zero, and its empty private scratch folder is removed.
fixture="${work}/fails-clean"
tmp="${work}/tmp/fails-clean"
mkdir -p "${fixture}" "${tmp}"
write_test "${fixture}/fails-test.sh" 'exit 1'
run_runner "${fixture}" "${tmp}"
leftover="$(find "${tmp}" -mindepth 1 -print -quit)"
if [ "${run_rc}" -ne 0 ] && [ -z "${leftover}" ]; then
  record fails-clean 1
else
  record fails-clean 0 "exit ${run_rc}, tmp left: ${leftover}, output: ${run_out}"
fi

# Two tests, the first failing: the run is non-zero and the second test still runs.
fixture="${work}/two-tests"
tmp="${work}/tmp/two-tests"
marker="${work}/second-test-marker"
mkdir -p "${fixture}" "${tmp}"
write_test "${fixture}/a-fails-test.sh" 'exit 1'
# shellcheck disable=SC2016 # the fake test expands RUNNER_TEST_MARKER itself when the runner runs it
write_test "${fixture}/b-runs-test.sh" 'printf "ran\n" > "${RUNNER_TEST_MARKER}"'
run_runner "${fixture}" "${tmp}"
if [ "${run_rc}" -ne 0 ] && [ -f "${marker}" ] && [ "$(cat "${marker}")" = "ran" ]; then
  record second-test-runs 1
else
  record second-test-runs 0 "exit ${run_rc}, marker: ${marker}, output: ${run_out}"
fi

# A failing test: non-zero, and the summary names it.
fixture="${work}/failed-summary"
tmp="${work}/tmp/failed-summary"
mkdir -p "${fixture}" "${tmp}"
write_test "${fixture}/fails-summary-test.sh" 'exit 1'
run_runner "${fixture}" "${tmp}"
if [ "${run_rc}" -ne 0 ] &&
  [[ "${run_out}" == *"scripts-test: failed:"* ]] &&
  [[ "${run_out}" == *"fails-summary-test.sh"* ]]; then
  record failed-summary 1
else
  record failed-summary 0 "exit ${run_rc}, output: ${run_out}"
fi

# A path that is not a folder: non-zero.
not_a_dir="${work}/not-a-directory"
tmp="${work}/tmp/not-a-directory"
mkdir -p "${tmp}"
printf 'not a folder\n' > "${not_a_dir}"
run_runner "${not_a_dir}" "${tmp}"
if [ "${run_rc}" -ne 0 ]; then
  record not-a-directory 1
else
  record not-a-directory 0 "exit ${run_rc}, output: ${run_out}"
fi

# A folder with no test scripts: non-zero, since running no test must not pass.
fixture="${work}/empty-folder"
tmp="${work}/tmp/empty-folder"
mkdir -p "${fixture}" "${tmp}"
run_runner "${fixture}" "${tmp}"
if [ "${run_rc}" -ne 0 ]; then
  record empty-folder 1
else
  record empty-folder 0 "exit ${run_rc}, output: ${run_out}"
fi

if [ "$(id -u)" -eq 0 ]; then
  printf 'SKIP test-breaks-its-tmpdir (running as root)\n'
else
  # A test that makes its TMPDIR unreadable: the runner reports it failed, still runs the second test, and
  # exits non-zero.
  fixture="${work}/breaks-tmpdir"
  tmp="${work}/tmp/breaks-tmpdir"
  marker="${work}/breaks-tmpdir-marker"
  mkdir -p "${fixture}" "${tmp}"
  # shellcheck disable=SC2016 # the fake test expands TMPDIR itself when the runner runs it
  write_test "${fixture}/a-breaks-tmpdir-test.sh" 'chmod 000 "${TMPDIR}"'
  # shellcheck disable=SC2016 # the fake test expands RUNNER_TEST_MARKER itself when the runner runs it
  write_test "${fixture}/b-runs-test.sh" 'printf "ran\n" > "${RUNNER_TEST_MARKER}"'
  run_runner "${fixture}" "${tmp}"
  if [ "${run_rc}" -ne 0 ] && [ -f "${marker}" ] && [ "$(cat "${marker}")" = "ran" ] &&
    [[ "${run_out}" == *"scripts-test: failed:"* ]] &&
    [[ "${run_out}" == *"a-breaks-tmpdir-test.sh"* ]]; then
    record test-breaks-its-tmpdir 1
  else
    record test-breaks-its-tmpdir 0 "exit ${run_rc}, marker: ${marker}, output: ${run_out}"
  fi
fi

printf 'run-script-tests-test: %d passed, %d failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
