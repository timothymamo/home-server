#!/usr/bin/env bash
# Tests .github/scripts/wg-easy-entrypoint.sh (issue #153 item 4): given the proxy compose file and the pinned
# wg-easy image's config JSON (the output of `docker image inspect <image> --format '{{json .Config}}'`), it exits
# 0 when the compose wg-easy service's entrypoint and command still match the image's Entrypoint and Cmd (the
# compose entrypoint prefixes home-dnat.sh before the image's own entrypoint and command), and exits non-zero
# naming the mismatch otherwise:
#   - a matching config passes;
#   - a changed image Entrypoint fails, naming Entrypoint;
#   - a changed image Cmd fails, naming Cmd/command;
#   - a compose file without a wg-easy service fails, naming wg-easy.
# The fixtures hold made-up image configs only; the matching one mirrors the values stacks/proxy/compose.yaml
# repeats from the pinned wg-easy image.
#
# Usage: .github/scripts/tests/wg-easy-entrypoint-test.sh
# Prints one line per case (PASS <name> or FAIL <name>: <why>) and exits non-zero when any case fails.
set -euo pipefail
export LC_ALL=C

test_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${test_dir}/../../.." && pwd)"
script="${repo_root}/.github/scripts/wg-easy-entrypoint.sh"
compose="${repo_root}/stacks/proxy/compose.yaml"
fixtures="${test_dir}/fixtures/wg-easy-entrypoint"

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

run_rc=0
run_output=''
run_check() {
  local compose_file="$1" config_file="$2"
  run_output=''
  run_rc=0
  if [ ! -f "${script}" ]; then
    run_rc=127
    run_output='the script does not exist'
    return
  fi
  if run_output="$(bash "${script}" "${compose_file}" "${config_file}" 2>&1)"; then
    run_rc=0
  else
    run_rc=$?
  fi
}

# The compose file matches the image config: exit 0.
run_check "${compose}" "${fixtures}/matching.json"
if [ "${run_rc}" -eq 0 ]; then
  record matching-config-passes 1
else
  record matching-config-passes 0 "expected exit 0, got ${run_rc}: ${run_output}"
fi

expect_mismatch() {
  local name="$1" compose_file="$2" config_file="$3" pattern="$4" problems=''
  run_check "${compose_file}" "${config_file}"
  if [ "${run_rc}" -eq 0 ]; then
    problems="expected a non-zero exit, got 0: ${run_output}"
  elif ! grep -Eqi -- "${pattern}" <<<"${run_output}"; then
    problems="expected a message matching '${pattern}', got '${run_output}'"
  fi
  if [ -z "${problems}" ]; then
    record "${name}" 1
  else
    record "${name}" 0 "${problems}"
  fi
}

expect_mismatch changed-entrypoint-fails "${compose}" "${fixtures}/changed-entrypoint.json" 'entrypoint'
expect_mismatch changed-cmd-fails "${compose}" "${fixtures}/changed-cmd.json" 'cmd|command'
expect_mismatch missing-wg-easy-service-fails \
  "${fixtures}/missing-wg-easy-compose.yaml" "${fixtures}/matching.json" 'wg-easy'

printf 'wg-easy-entrypoint-test: %d passed, %d failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
