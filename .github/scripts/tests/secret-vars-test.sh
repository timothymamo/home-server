#!/usr/bin/env bash
# Tests for dev/secret-vars.sh: a YAML key whose name contains password, passwd, passphrase, credential,
# secret, token, private_key, api_key or apikey (case-insensitive) is refused when set in roles/*/vars/**,
# in a playbook under playbooks/ (play vars or set_fact), in inventories/*/group_vars/** or in
# inventories/home/** outside *.sops.yaml; it is allowed in roles/*/defaults/**, inventories/example/**,
# molecule/**, *.sops.yaml, and never matched in a comment or a value. The script is run as
# `bash dev/secret-vars.sh <root>` on scratch trees built in a mktemp -d directory (never committed), and
# once on the real repository root.
#
# Usage: .github/scripts/tests/secret-vars-test.sh
# Prints one line per case (PASS <name> or FAIL <name>: <why>) and exits non-zero when any case fails.
set -euo pipefail
export LC_ALL=C

test_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${test_dir}/../../.." && pwd)"
script="${repo_root}/dev/secret-vars.sh"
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

# --- Flow mappings, set_fact k=v, INI inventories and the pass, credential, apikey and passphrase names. ---
expect_reject playbook-flow-mapping-password playbooks/example.yml \
  $'- name: Example play\n  hosts: all\n  vars: {x_password: changeme}\n  tasks: []\n' x_password
expect_reject playbook-set-fact-equals-token playbooks/example.yml \
  $'- name: Example play\n  hosts: all\n  tasks:\n    - name: Set a fact\n      ansible.builtin.set_fact: x_token=changeme\n' \
  x_token
expect_reject inventory-ini-group-vars-password inventories/staging/hosts.ini \
  $'[all:vars]\nx_password=changeme\n' x_password
expect_reject inventory-ini-host-var-token inventories/home/hosts.ini \
  $'[all]\nhost1 x_token=changeme\n' x_token
expect_reject role-vars-passphrase roles/example/vars/main.yml \
  $'x_passphrase: changeme\n' x_passphrase
expect_reject role-vars-pass roles/example/vars/main.yml \
  $'db_pass: changeme\n' db_pass
expect_reject role-vars-apikey roles/example/vars/main.yml \
  $'x_apikey: changeme\n' x_apikey
expect_reject role-vars-credential roles/example/vars/main.yml \
  $'x_credential: changeme\n' x_credential

# --- Spacing forms: a flow mapping with no space after the colon, and a name = value pair with spaces around
# the equals sign, are refused too. ---
expect_reject playbook-flow-mapping-no-space-quoted-password playbooks/example.yml \
  $'- name: Example play\n  hosts: all\n  vars: {"x_password":"changeme"}\n  tasks: []\n' x_password
expect_reject playbook-flow-mapping-no-space-plain-password playbooks/example.yml \
  $'- name: Example play\n  hosts: all\n  vars: {x_password:changeme}\n  tasks: []\n' x_password
expect_reject inventory-ini-spaced-equals-password inventories/staging/hosts.ini \
  $'[all:vars]\nx_password = changeme\n' x_password
expect_reject playbook-set-fact-spaced-equals-password playbooks/example.yml \
  $'- name: Example play\n  hosts: all\n  tasks:\n    - name: Set a fact\n      ansible.builtin.set_fact: x_password = changeme\n' \
  x_password

# --- INI equals-sign edge cases and flow-key tab spacing: Ansible's INI parser splits on the first =, so
# x_password==changeme sets x_password to =changeme, and a tab before or after the = or before a flow key's
# colon is accepted by Ansible's libyaml loader, so all are refused too. ---
expect_reject inventory-ini-double-equals-password inventories/staging/hosts.ini \
  $'[all:vars]\nx_password==changeme\n' x_password
expect_reject inventory-ini-tab-equals-password inventories/staging/hosts.ini \
  $'[all:vars]\nx_password\t=\tchangeme\n' x_password
expect_reject playbook-flow-mapping-tab-quoted-password playbooks/example.yml \
  $'- name: Example play\n  hosts: all\n  vars: {"x_password"\t: changeme}\n  tasks: []\n' x_password

# --- A space or tab before the colon of a plain flow key is accepted by Ansible's libyaml loader, and a
# spaced == in an INI inventory splits on the first =, setting x_password to = changeme; all are refused too. ---
expect_reject playbook-flow-mapping-space-plain-password playbooks/example.yml \
  $'- name: Example play\n  hosts: all\n  vars: {x_password : changeme}\n  tasks: []\n' x_password
expect_reject playbook-flow-mapping-tab-plain-password playbooks/example.yml \
  $'- name: Example play\n  hosts: all\n  vars: {x_password\t: changeme}\n  tasks: []\n' x_password
expect_reject inventory-ini-spaced-double-equals-password inventories/staging/hosts.ini \
  $'[all:vars]\nx_password == changeme\n' x_password

# --- Block keys: a tab after the colon and a space before it are accepted by Ansible's libyaml loader and
# still name the same key, so both are refused. An extensionless INI inventory outside group_vars/ and
# host_vars/ still splits on the first = (x_password == changeme sets x_password), and is refused. ---
expect_reject role-vars-block-key-tab-after-colon roles/example/vars/main.yml \
  $'x_password:\tchangeme\n' x_password
expect_reject role-vars-block-key-space-before-colon roles/example/vars/main.yml \
  $'x_password : changeme\n' x_password
expect_reject inventory-extensionless-ini-spaced-equals inventories/staging/hosts \
  $'[all:vars]\nx_password == changeme\n' x_password

# --- A failing path is printed with every byte outside [A-Za-z0-9._/-] shown as ?, like sops-encrypted-values.sh's
# shown_name, so a control character or newline in a file name never reaches the log. ---
sanitised_root="${work}/sanitised-path"
mkdir -p "${sanitised_root}/roles/example/vars"
printf '%s' $'x_password: changeme\n' > "${sanitised_root}/roles/example/vars/bad"$'\t'"name.yml"
printf '%s' $'x_password: changeme\n' > "${sanitised_root}/roles/example/vars/bad"$'\n'"name.yml"
run_lint "${sanitised_root}"
sanitised_lines="$(printf '%s\n' "${run_out}" | grep -c 'secret-vars: roles/example/vars/bad?name.yml:' || true)"
raw_tab=$'bad\tname.yml'
raw_newline=$'bad\nname.yml'
if [ "${run_rc}" -ne 0 ] && [ "${sanitised_lines}" -ge 2 ] \
  && [[ "${run_out}" != *"${raw_tab}"* ]] && [[ "${run_out}" != *"${raw_newline}"* ]]; then
  record path-sanitised-control-and-newline 1
else
  record path-sanitised-control-and-newline 0 \
    "expected both bad paths shown as bad?name.yml without raw control or newline bytes, rc=${run_rc}: ${run_out}"
fi

# --- Extensionless files under group_vars/ and host_vars/ are YAML, not INI (Ansible loads them with its
# libyaml loader), so a spaced == there is not an INI variable assignment and is accepted. ---
extensionless_root="${work}/extensionless-yaml"
write_file "${extensionless_root}" inventories/staging/group_vars/all \
  $'example_note: x_password == changeme\n'
write_file "${extensionless_root}" inventories/staging/host_vars/host1 \
  $'example_other: x_token == changeme\n'
run_lint "${extensionless_root}"
if [ "${run_rc}" -eq 0 ]; then
  record extensionless-group-and-host-vars-yaml 1
else
  record extensionless-group-and-host-vars-yaml 0 "expected accept, rc=${run_rc}: ${run_out}"
fi

# --- Semicolon comments in INI inventories are comments, like # lines, and are accepted. ---
semicolon_root="${work}/semicolon-comment"
write_file "${semicolon_root}" inventories/staging/hosts.ini \
  $'; a comment about x_password=changeme and x_token=changeme\n[all:vars]\nexample=ok\n'
run_lint "${semicolon_root}"
if [ "${run_rc}" -eq 0 ]; then
  record semicolon-comment-ini 1
else
  record semicolon-comment-ini 0 "expected accept, rc=${run_rc}: ${run_out}"
fi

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
  $'# a comment about password, passwd, secret, token, private_key and api_key\nnote: "a value with password and secret and token"\nx_message: changeme\nx_message = hello\n'
write_file "${allowed_root}" playbooks/example.yml \
  $'# a comment naming password and api_key\n- name: Example play\n  hosts: all\n  vars:\n    example_note: "token secret password"\n  tasks:\n    - name: Example comparison task\n      ansible.builtin.debug:\n        msg: example\n      when: x_password == changeme\n'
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
