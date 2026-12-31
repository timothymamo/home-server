#!/usr/bin/env bash
# Tests for .github/scripts/ci-skip-readers.sh: builds a small fixture root per case in a mktemp -d directory
# (never committed) and checks that the guard fails when a molecule input names a path on the molecule skip list
# of ci-skip-decision.sh, and passes otherwise (issue #133). No network. Every case fails while the script under
# test is missing.
#
# Usage: .github/scripts/tests/ci-skip-readers-test.sh
# Prints one line per case (PASS <name> or FAIL <name>: <why>) and exits non-zero when any case fails.
set -euo pipefail
export LC_ALL=C

test_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${test_dir}/../ci-skip-readers.sh"
repo_root="$(git -C "${test_dir}" rev-parse --show-toplevel)"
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

new_root() {
  root="${work}/$1"
  mkdir -p "${root}"
}

put() {
  local path="$1" content="$2" dir
  dir="$(dirname "${path}")"
  [ "${dir}" = . ] || mkdir -p "${root}/${dir}"
  printf '%s' "${content}" > "${root}/${path}"
}

run_script() {
  local name="$1"
  shift
  rc=0
  out=''
  if out="$(bash "${script}" "$@" 2>"${work}/${name}.stderr")"; then
    rc=0
  else
    rc=$?
  fi
  err="$(< "${work}/${name}.stderr")"
}

expect_ok() {
  local name="$1"
  if [ ! -f "${script}" ]; then
    record "${name}" 0 "missing ${script}"
  elif [ "${rc}" -eq 0 ]; then
    record "${name}" 1
  else
    record "${name}" 0 "expected exit 0, rc=${rc} (stderr: ${err})"
  fi
}

expect_fail() {
  local name="$1" missing='' token
  shift
  if [ ! -f "${script}" ]; then
    record "${name}" 0 "missing ${script}"
    return
  fi
  if [ "${rc}" -eq 0 ]; then
    record "${name}" 0 "expected non-zero exit, got 0 (stdout: ${out})"
    return
  fi
  for token in "$@"; do
    [[ "${err}" == *"${token}"* ]] || missing="${missing:+${missing}, }${token}"
  done
  if [ -n "${missing}" ]; then
    record "${name}" 0 "stderr lacks ${missing}: ${err}"
  else
    record "${name}" 1
  fi
}

# A clean molecule input exits 0.
new_root clean
put molecule/x/converge.yml $'- name: fixture\n  hosts: all\n  tasks: []\n'
run_script clean "${root}"
expect_ok clean

# A molecule input reading anything under inventories/home/host_vars/ fails and names the file.
new_root reads-host-vars
put molecule/x/converge.yml $'- name: read host vars\n  hosts: all\n  tasks:\n    - ansible.builtin.include_vars: ../../inventories/home/host_vars/homeserver/main.yml\n'
run_script reads-host-vars "${root}"
expect_fail reads-host-vars "molecule/x/converge.yml" "inventories/home/host_vars"

# A role task reading inventories/home/hosts.yml fails.
new_root reads-home-hosts
put roles/r/tasks/main.yml $'- name: read hosts\n  ansible.builtin.debug:\n    msg: "{{ lookup(\'file\', playbook_dir ~ \'/../../inventories/home/hosts.yml\') }}"\n'
run_script reads-home-hosts "${root}"
expect_fail reads-home-hosts "roles/r/tasks/main.yml" "inventories/home/hosts.yml"

# A role task running a script in dev/ fails.
new_root reads-dev
put roles/r/tasks/main.yml $'- name: run dev script\n  ansible.builtin.script: ../../dev/foo.sh\n'
run_script reads-dev "${root}"
expect_fail reads-dev "roles/r/tasks/main.yml" "dev/"

# A make include copying from .githooks/ fails.
new_root reads-githooks
put mk/x.mk $'cp .githooks/pre-commit x\n'
run_script reads-githooks "${root}"
expect_fail reads-githooks "mk/x.mk" ".githooks/"

# A molecule input copying bootstrap/preseed.cfg fails.
new_root reads-preseed
put molecule/x/converge.yml $'- name: copy preseed\n  ansible.builtin.copy:\n    src: bootstrap/preseed.cfg\n    dest: /tmp/preseed.cfg\n'
run_script reads-preseed "${root}"
expect_fail reads-preseed "molecule/x/converge.yml" "bootstrap/preseed.cfg"

# A molecule config naming .yamllint fails.
new_root reads-yamllint
put molecule/x/molecule.yml $'lint: .yamllint\n'
run_script reads-yamllint "${root}"
expect_fail reads-yamllint "molecule/x/molecule.yml" ".yamllint"

# A mention in a comment line alone is not a read.
new_root comment-only
put roles/r/tasks/main.yml $'# reads inventories/home/hosts.yml\n- name: fixture\n  ansible.builtin.debug:\n    msg: ok\n'
run_script comment-only "${root}"
expect_ok comment-only

# A file outside the molecule job's inputs is not scanned.
new_root outside-inputs
put docs/x.md $'read dev/foo.sh\n'
run_script outside-inputs "${root}"
expect_ok outside-inputs

# A symlink in a molecule input pointing into a listed folder fails.
new_root symlink
mkdir -p "${root}/roles/r/files" "${root}/dev"
put dev/foo.sh $'#!/bin/sh\necho ok\n'
ln -s ../../../dev/foo.sh "${root}/roles/r/files/link"
run_script symlink "${root}"
expect_fail symlink

# A folder entry matches only at the repository root: roles/dev/ is not dev/.
new_root folder-boundary-roles-dev
put roles/dev/tasks/main.yml $'- name: own folder\n  ansible.builtin.debug:\n    msg: "roles/dev/"\n'
run_script folder-boundary-roles-dev "${root}"
expect_ok folder-boundary-roles-dev

# A file entry matches only the root file: .gitignore is a finding, roles/x/.gitignore is not.
new_root gitignore-root
put roles/r/tasks/main.yml $'- name: copy gitignore\n  ansible.builtin.copy:\n    src: .gitignore\n    dest: /tmp/gitignore\n'
run_script gitignore-root "${root}"
expect_fail gitignore-root "roles/r/tasks/main.yml" ".gitignore"

new_root gitignore-nested
put roles/r/tasks/main.yml $'- name: copy nested gitignore\n  ansible.builtin.copy:\n    src: roles/x/.gitignore\n    dest: /tmp/gitignore\n'
run_script gitignore-nested "${root}"
expect_ok gitignore-nested

# Wrong invocations fail.
run_script no-arg
expect_fail no-arg

run_script bad-root "${work}/does-not-exist"
expect_fail bad-root

# The guard on this repository itself: no molecule input reads a skipped path.
run_script this-repo "${repo_root}"
expect_ok this-repo

printf 'ci-skip-readers-test: %d passed, %d failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
