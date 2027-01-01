#!/usr/bin/env bash
# Tests that make lint's yamllint and ansible-lint leave the encrypted files (*.sops.yaml, in any folder) to
# .github/scripts/sops-encrypted-values.sh, and still lint every other YAML file. sops writes a shape yamllint
# --strict refuses (lines over 120 characters, #ENC[...] comments with no space after the #, no ---) and that
# cannot be reformatted by hand, so .yamllint ignores those files and .ansible-lint excludes them (issue #66).
#
# Each case builds a scratch tree in a mktemp -d directory (never committed): copies of the repository's
# .yamllint and .ansible-lint, and a made-up sops-shaped file under inventories/ (made-up ENC[...] strings, no
# key, no real value). It runs yamllint --strict and ansible-lint on inventories/ there, as make lint does on
# the repository. The sops-shaped file must pass both; the same lines in a plain *.yml must fail both.
#
# Usage: .github/scripts/tests/lint-sops-test.sh
# Prints one line per case (PASS <name> or FAIL <name>: <why>) and exits non-zero when any case fails.
set -euo pipefail
export LC_ALL=C

test_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${test_dir}/../../.." && pwd)"
work="$(mktemp -d)"
# Remove the scratch folder however the script ends; a signal exits through the EXIT trap too.
trap 'rm -rf -- "${work}"' EXIT
trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM

for tool in yamllint ansible-lint; do
  if ! command -v "${tool}" >/dev/null; then
    echo "lint-sops-test: ${tool} is not installed (tools/requirements.txt)" >&2
    exit 1
  fi
done
# ansible-lint wants the folder of its own Python environment on the PATH (mk/lang.mk's lint says why).
lint_bin="$(dirname "$(realpath "$(command -v ansible-lint)")")"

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

# The shape sops v3 writes for an age-only file, with made-up values: no ---, an encrypted comment, encrypted
# values and the age armour on lines far over 120 characters.
long="$(printf 'A%.0s' $(seq 1 160))"
sops_shaped="#ENC[AES256_GCM,data:${long},iv:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=,tag:AAAAAAAAAAAAAAAAAAAAAA==,type:comment]
example_value: ENC[AES256_GCM,data:${long},iv:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=,tag:AAAAAAAAAAAAAAAAAAAAAA==,type:str]
sops:
    lastmodified: \"2026-01-01T00:00:00Z\"
    mac: ENC[AES256_GCM,data:${long},iv:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=,tag:AAAAAAAAAAAAAAAAAAAAAA==,type:str]
    unencrypted_suffix: _unencrypted
    version: 3.13.3
"

# Builds a scratch tree holding the repository's lint configuration and one file at <path> under it.
make_tree() {
  local root="$1" path="$2"
  mkdir -p "${root}/$(dirname "${path}")"
  cp "${repo_root}/.yamllint" "${repo_root}/.ansible-lint" "${root}/"
  printf '%s' "${sops_shaped}" > "${root}/${path}"
  git -C "${root}" init -q
}

run_rc=0
run_out=''
run_tool() {
  local root="$1"
  shift
  # Ansible refuses to start in the C locale.
  if run_out="$(cd "${root}" && LC_ALL=C.UTF-8 PATH="${lint_bin}:${PATH}" "$@" 2>&1)"; then
    run_rc=0
  else
    run_rc=$?
  fi
}

# expect <name> <path> <pass|fail>: yamllint --strict and ansible-lint on inventories/ of a tree holding <path>.
expect() {
  local name="$1" path="$2" want="$3"
  local root="${work}/${name}"
  make_tree "${root}" "${path}"
  local tool_name finding
  for tool_name in yamllint ansible-lint; do
    if [ "${tool_name}" = yamllint ]; then
      run_tool "${root}" yamllint --strict inventories
      finding='line too long'
    else
      run_tool "${root}" ansible-lint inventories
      finding='yaml[line-length]'
    fi
    if [ "${want}" = pass ] && [ "${run_rc}" -ne 0 ]; then
      record "${name}/${tool_name}" 0 "expected to pass, failed: ${run_out}"
    elif [ "${want}" = fail ] && [ "${run_rc}" -eq 0 ]; then
      record "${name}/${tool_name}" 0 "expected to fail, passed: ${run_out}"
    elif [ "${want}" = fail ] && [[ "${run_out}" != *"${finding}"* ]]; then
      record "${name}/${tool_name}" 0 "failed, but not with ${finding}: ${run_out}"
    else
      record "${name}/${tool_name}" 1
    fi
  done
}

expect sops-in-host-vars inventories/home/host_vars/homeserver/secrets.sops.yaml pass
expect sops-in-group-vars inventories/home/group_vars/all/other.sops.yaml pass
expect sops-yml-extension inventories/home/host_vars/homeserver/secrets.sops.yml pass
expect plain-yml-same-lines inventories/home/host_vars/homeserver/secrets.yml fail
expect plain-yaml-same-lines inventories/home/host_vars/homeserver/secrets.yaml fail

printf '%d passed, %d failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
