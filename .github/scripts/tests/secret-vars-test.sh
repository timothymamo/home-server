#!/usr/bin/env bash
# Tests for dev/secret-vars.sh: a YAML key whose name contains password, passwd, secret, token, private_key or
# api_key (case-insensitive) is refused when set in roles/*/vars/**, in a playbook under playbooks/ (play
# vars or set_fact), in inventories/*/group_vars/** or in inventories/home/** outside *.sops.yaml; it is
# allowed in roles/*/defaults/**, inventories/example/**, molecule/**, *.sops.yaml, and never matched in a
# comment or a value. The script is run as `bash dev/secret-vars.sh <root>` on scratch trees built in a
# mktemp -d directory (never committed), and once on the real repository root.
#
# Usage: .github/scripts/tests/secret-vars-test.sh
# Prints one line per case (PASS <name> or FAIL <name>: <why>) and exits non-zero when any case fails.
set -euo pipefail
export LC_ALL=C

test_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${test_dir}/../../.." && pwd)"
script="${repo_root}/dev/secret-vars.sh"
work="$(mktemp -d)"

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

write_file() {
  local root="$1" path="$2" content="$3"
  mkdir -p "$(dirname "${root}/${path}")"
  printf '%s' "${content}" > "${root}/${path}"
}

run_rc=0
run_out=''
run_lint() {
  local root="$1"
  if run_out="$(bash "${script}" "${root}" 2>&1)"; then
    run_rc=0
  else
    run_rc=$?
  fi
}

expect_reject() {
  local name="$1" path="$2" content="$3" key="$4"
  local root="${work}/${name}"
  mkdir -p "${root}"
  write_file "${root}" "${path}" "${content}"
  run_lint "${root}"
  if [ "${run_rc}" -eq 0 ]; then
    record "${name}" 0 "expected reject, accepted: ${run_out}"
  elif [[ "${run_out}" != *"${path}"* ]]; then
    record "${name}" 0 "rejected but output does not name ${path}: ${run_out}"
  elif [[ "${run_out}" != *"${key}"* ]]; then
    record "${name}" 0 "rejected but output does not name ${key}: ${run_out}"
  else
    record "${name}" 1
  fi
}

# --- Refused locations and every secret-named key word, case-insensitively. ---
expect_reject role-vars-password roles/example/vars/main.yml \
  $'example_db_password: changeme\n' example_db_password
expect_reject role-vars-nested-passwd roles/example/vars/nested/extra.yml \
  $'db_passwd: changeme\n' db_passwd
expect_reject playbook-vars-secret-case playbooks/example.yml \
  $'- name: Example play\n  hosts: all\n  vars:\n    Example_Secret_Value: changeme\n  tasks: []\n' \
  Example_Secret_Value
expect_reject playbook-set-fact-token playbooks/example.yml \
  $'- name: Example play\n  hosts: all\n  tasks:\n    - name: Set a fact\n      ansible.builtin.set_fact:\n        api_token: changeme\n' \
  api_token
expect_reject inventory-home-host-vars-private-key inventories/home/host_vars/homeserver.yml \
  $'tls_private_key: changeme\n' tls_private_key
expect_reject inventory-home-group-vars-api-key inventories/home/group_vars/all.yml \
  $'service_api_key: changeme\n' service_api_key
expect_reject inventory-other-group-vars-secret inventories/staging/group_vars/all.yml \
  $'example_secret: changeme\n' example_secret

# --- Allowed locations, names in comments and values, and *.sops.yaml in inventories/home. ---
allowed_root="${work}/allowed"
write_file "${allowed_root}" roles/example/defaults/main.yml \
  $'example_password: changeme\nexample_token: changeme\n'
write_file "${allowed_root}" inventories/example/host_vars/homeserver.yml \
  $'users_admin_password_hash: changeme\nexample_api_key: changeme\n'
write_file "${allowed_root}" inventories/example/group_vars/all.yml \
  $'example_secret: changeme\n'
write_file "${allowed_root}" molecule/example/converge.yml \
  $'example_private_key: changeme\n'
write_file "${allowed_root}" inventories/home/host_vars/homeserver/secrets.sops.yaml \
  $'users_admin_password_hash: ENC[AES256_GCM,data:YWJj,iv:YWJj,tag:YWJj,type:str]\n'
write_file "${allowed_root}" inventories/home/host_vars/homeserver.yml \
  $'pull_repo_url: https://example.com/example/home-server.git\n'
write_file "${allowed_root}" roles/example/vars/main.yml \
  $'# a comment about password, passwd, secret, token, private_key and api_key\nnote: "a value with password and secret and token"\n'
write_file "${allowed_root}" playbooks/example.yml \
  $'# a comment naming password and api_key\n- name: Example play\n  hosts: all\n  vars:\n    example_note: "token secret password"\n  tasks: []\n'
run_lint "${allowed_root}"
if [ "${run_rc}" -eq 0 ]; then
  record allowed-locations-and-non-key-words 1
else
  record allowed-locations-and-non-key-words 0 "expected accept, rc=${run_rc}: ${run_out}"
fi

# --- The real repository tree passes the lint. ---
run_lint "${repo_root}"
if [ "${run_rc}" -eq 0 ]; then
  record real-repository-clean 1
else
  record real-repository-clean 0 "expected accept, rc=${run_rc}: ${run_out}"
fi

printf 'secret-vars-test: %d passed, %d failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
