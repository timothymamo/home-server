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
use_script="${script}"
repo_root="$(git -C "${test_dir}" rev-parse --show-toplevel)"
work="$(mktemp -d)"
# Remove the scratch folder however the script ends; a signal exits through the EXIT trap too. The chmod gives
# back the permissions the unreadable-* cases take away, in case the script ends before they do.
trap 'chmod -R u+rwX -- "${work}" 2>/dev/null || true; rm -rf -- "${work}"' EXIT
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

new_root() {
  root="${work}/$1"
  mkdir -p "${root}/molecule"
  printf '' > "${root}/Makefile"
}

new_bare_root() {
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
  if out="$(bash "${use_script}" "$@" 2>"${work}/${name}.stderr")"; then
    rc=0
  else
    rc=$?
  fi
  err="$(< "${work}/${name}.stderr")"
}

expect_ok() {
  local name="$1"
  if [ ! -f "${use_script}" ]; then
    record "${name}" 0 "missing ${use_script}"
  elif [ "${rc}" -eq 0 ]; then
    record "${name}" 1
  else
    record "${name}" 0 "expected exit 0, rc=${rc} (stderr: ${err})"
  fi
}

expect_fail() {
  local name="$1" missing='' token
  shift
  if [ ! -f "${use_script}" ]; then
    record "${name}" 0 "missing ${use_script}"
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

expect_exit() {
  local name="$1" want="$2"
  if [ ! -f "${use_script}" ]; then
    record "${name}" 0 "missing ${use_script}"
  elif [ "${rc}" -eq "${want}" ]; then
    record "${name}" 1
  else
    record "${name}" 0 "expected exit ${want}, got ${rc} (stderr: ${err})"
  fi
}

new_stub_guard() {
  local name="$1" content="$2" guard_dir
  use_script="${script}"
  [ -f "${script}" ] || return 0
  guard_dir="$(mktemp -d "${work}/${name}.guard.XXXXXX")"
  cp "${script}" "${guard_dir}/ci-skip-readers.sh"
  printf '%s' "${content}" > "${guard_dir}/ci-skip-decision.sh"
  use_script="${guard_dir}/ci-skip-readers.sh"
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
expect_fail symlink "roles/r/files/link" "dev/"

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

# A. Mentions after a template or shell expansion still name the entry.
new_root jinja-root-dev
put roles/r/tasks/main.yml $'- name: run dev script\n  ansible.builtin.script:\n    src: "{{ playbook_dir }}/../../dev/foo.sh"\n'
run_script jinja-root-dev "${root}"
expect_fail jinja-root-dev "roles/r/tasks/main.yml" "dev/"

new_root jinja-var-dev
put roles/r/tasks/main.yml $'- name: run dev script\n  ansible.builtin.script:\n    src: "{{ repo_root }}/dev/foo.sh"\n'
run_script jinja-var-dev "${root}"
expect_fail jinja-var-dev "roles/r/tasks/main.yml" "dev/"

new_root shell-brace-var-githooks
put molecule/x/molecule.yml $'env:\n  X: "${MOLECULE_PROJECT_DIRECTORY}/.githooks/pre-commit"\n'
run_script shell-brace-var-githooks "${root}"
expect_fail shell-brace-var-githooks "molecule/x/molecule.yml" ".githooks/"

new_root shell-var-dev
put mk/x.mk $'\t$MOLECULE_PROJECT_DIRECTORY/dev/foo.sh\n'
run_script shell-var-dev "${root}"
expect_fail shell-var-dev "mk/x.mk" "dev/"

new_root make-curdir-dev
put Makefile $'\t$(CURDIR)/dev/foo.sh\n'
run_script make-curdir-dev "${root}"
expect_fail make-curdir-dev "Makefile" "dev/"

new_root quoted-var-dev
put Makefile $'\tcp "$ROOT"/dev/foo.sh x\n'
run_script quoted-var-dev "${root}"
expect_fail quoted-var-dev "Makefile" "dev/"

new_root quoted-brace-var-dev
put bootstrap/x.sh $'cp "${ROOT}"/dev/foo.sh x\n'
run_script quoted-brace-var-dev "${root}"
expect_fail quoted-brace-var-dev "bootstrap/x.sh" "dev/"

new_root quoted-subshell-gitignore
put bootstrap/x.sh $'cat "$(git rev-parse --show-toplevel)"/.gitignore\n'
run_script quoted-subshell-gitignore "${root}"
expect_fail quoted-subshell-gitignore "bootstrap/x.sh" ".gitignore"

new_root array-index-dev
put bootstrap/x.sh $'cp ${arr[0]}/dev/foo.sh x\n'
run_script array-index-dev "${root}"
expect_fail array-index-dev "bootstrap/x.sh" "dev/"

new_root positional-dev
put bootstrap/x.sh $'cp $1/dev/a.sh x\n'
run_script positional-dev "${root}"
expect_fail positional-dev "bootstrap/x.sh" "dev/"

new_root quoted-positional-gitignore
put bootstrap/x.sh $'cat "$1"/.gitignore\n'
run_script quoted-positional-gitignore "${root}"
expect_fail quoted-positional-gitignore "bootstrap/x.sh" ".gitignore"

new_root double-slash-var-dev
put bootstrap/x.sh $'cp "$ROOT"//dev/x.sh y\n'
run_script double-slash-var-dev "${root}"
expect_fail double-slash-var-dev "bootstrap/x.sh" "dev/"

new_root quoted-devnull-ok
put bootstrap/x.sh $'cat "/dev/null" \'/dev/null\'\n'
run_script quoted-devnull-ok "${root}"
expect_ok quoted-devnull-ok

new_root dev-null-ok
put roles/r/tasks/main.yml $'- name: discard output\n  ansible.builtin.command: cat /dev/null\n'
run_script dev-null-ok "${root}"
expect_ok dev-null-ok

# Make rules that make test reaches (its prerequisites, sub-makes and continuations) are never exempt.
new_root test-prerequisite
put Makefile $'test: helper\nhelper:\n\t@dev/host-wheels.sh\n'
run_script test-prerequisite "${root}"
expect_fail test-prerequisite "Makefile" "dev/"

new_root test-submake
put Makefile $'test:\n\t$(MAKE) helper\n\nhelper:\n\t@dev/host-wheels.sh\n'
run_script test-submake "${root}"
expect_fail test-submake "Makefile" "dev/"

new_root test-indented-header
put Makefile $' test:\n\t@dev/host-wheels.sh\n'
run_script test-indented-header "${root}"
expect_fail test-indented-header "Makefile" "dev/"

new_root test-continued-header
put Makefile $'test: foo \\\n  bar\n\t@dev/host-wheels.sh\n'
run_script test-continued-header "${root}"
expect_fail test-continued-header "Makefile" "dev/"

new_root test-untabbed-continuation
put Makefile $'test:\n\t@echo a; \\\n@dev/host-wheels.sh\n'
run_script test-untabbed-continuation "${root}"
expect_fail test-untabbed-continuation "Makefile" "dev/"

new_root test-variable-target
put Makefile $'TT := test\n$(TT):\n\t@dev/host-wheels.sh\n'
run_script test-variable-target "${root}"
expect_fail test-variable-target "Makefile" "dev/"

new_root test-plain-make
put Makefile $'test:\n\t@make --no-print-directory helper\n\nhelper:\n\t@dev/host-wheels.sh\n'
run_script test-plain-make "${root}"
expect_fail test-plain-make "Makefile" "dev/"

new_root test-brace-make
put Makefile $'test:\n\t${MAKE} helper\n\nhelper:\n\t@dev/host-wheels.sh\n'
run_script test-brace-make "${root}"
expect_fail test-brace-make "Makefile" "dev/"

new_root test-variable-prereq
put Makefile $'test: $(DEPS)\n\nother:\n\t@dev/host-wheels.sh\n'
run_script test-variable-prereq "${root}"
expect_fail test-variable-prereq "Makefile" "dev/"

new_root test-variable-submake
put Makefile $'test:\n\t$(MAKE) $(HELPER)\n\nother:\n\t@dev/host-wheels.sh\n'
run_script test-variable-submake "${root}"
expect_fail test-variable-submake "Makefile" "dev/"

new_root test-in-mk-reaches-makefile
put Makefile $'helper:\n\t@dev/host-wheels.sh\n'
put mk/x.mk $'test: helper\n'
run_script test-in-mk-reaches-makefile "${root}"
expect_fail test-in-mk-reaches-makefile "Makefile" "dev/"

new_root define-block-ok
put Makefile $'define X\ntest: ; @echo from-define\nendef\n\nother:\n\t@dev/host-wheels.sh\n'
run_script define-block-ok "${root}"
expect_ok define-block-ok

# A define body is still scanned as text: a listed path inside it is a finding.
new_root define-block-body-checked
put Makefile $'define X\ntest: ; @dev/host-wheels.sh\nendef\n'
run_script define-block-body-checked "${root}"
expect_fail define-block-body-checked "Makefile" "dev/"

new_root conditional-keeps-rule
put Makefile $'test:\nifeq ($(A),1)\n\t@dev/host-wheels.sh\nendif\n'
run_script conditional-keeps-rule "${root}"
expect_fail conditional-keeps-rule "Makefile" "dev/"

new_root allowlisted-line-elsewhere-ok
put Makefile $'host-wheels-check:\n\t@dev/host-wheels.sh\n'
run_script allowlisted-line-elsewhere-ok "${root}"
expect_ok allowlisted-line-elsewhere-ok

# B. Folder entries match with or without their slash, and so do parents of listed paths.
new_root folder-no-slash
put molecule/x/molecule.yml $'host_vars: ../../inventories/home/host_vars\n'
run_script folder-no-slash "${root}"
expect_fail folder-no-slash "molecule/x/molecule.yml" "inventories/home/host_vars"

new_root parent-folder-mention
put roles/r/tasks/main.yml $'- name: list parent\n  ansible.builtin.file:\n    path: "{{ playbook_dir }}/../../inventories/home"\n    state: directory\n'
run_script parent-folder-mention "${root}"
expect_fail parent-folder-mention "roles/r/tasks/main.yml" "inventories/home"

new_root home-subfolder-mention
put molecule/x/converge.yml $'- name: list subfolder\n  hosts: all\n  tasks:\n    - ansible.builtin.include_vars:\n        dir: "{{ root }}/inventories/home/group_vars"\n'
run_script home-subfolder-mention "${root}"
expect_fail home-subfolder-mention "molecule/x/converge.yml" "inventories/home"

new_root double-slash-home
put molecule/x/converge.yml $'- name: read host vars\n  hosts: all\n  tasks:\n    - ansible.builtin.include_vars:\n        dir: inventories/home//host_vars/homeserver\n'
run_script double-slash-home "${root}"
expect_fail double-slash-home "molecule/x/converge.yml" "inventories/home"

new_root symlink-to-parent
mkdir -p "${root}/roles/r/files" "${root}/inventories/home/host_vars/homeserver"
put inventories/home/host_vars/homeserver/main.yml $'value: fixture\n'
ln -s ../../../inventories/home "${root}/roles/r/files/link"
run_script symlink-to-parent "${root}"
expect_fail symlink-to-parent "roles/r/files/link" "inventories/home"

new_root symlink-to-home-subfolder
mkdir -p "${root}/roles/r/files" "${root}/inventories/home/group_vars"
ln -s ../../../inventories/home/group_vars "${root}/roles/r/files/gv"
run_script symlink-to-home-subfolder "${root}"
expect_fail symlink-to-home-subfolder "roles/r/files/gv" "inventories/home"

new_root symlink-chain
mkdir -p "${root}/roles/r/files" "${root}/dev"
put dev/foo.sh $'#!/bin/sh\necho ok\n'
ln -s dev "${root}/linkdir"
ln -s ../../../linkdir "${root}/roles/r/files/link"
run_script symlink-chain "${root}"
expect_fail symlink-chain "roles/r/files/link" "dev"

new_root symlink-loop
mkdir -p "${root}/roles/r/files"
ln -s b "${root}/roles/r/files/a"
ln -s a "${root}/roles/r/files/b"
run_script symlink-loop "${root}"
expect_fail symlink-loop "roles/r/files/a"

new_root symlink-to-file
mkdir -p "${root}/roles/r/files"
put .gitignore $'ignored\n'
ln -s ../../../.gitignore "${root}/roles/r/files/link"
run_script symlink-to-file "${root}"
expect_fail symlink-to-file "roles/r/files/link" ".gitignore"

new_root devnull-word
put roles/r/tasks/main.yml $'- name: developer notes\n  ansible.builtin.debug:\n    msg: "developer device devnull"\n'
run_script devnull-word "${root}"
expect_ok devnull-word

# C. The *.sops.yaml suffix rule is guarded too.
new_root reads-home-sops
put roles/r/tasks/main.yml $'- name: read encrypted values\n  ansible.builtin.copy:\n    src: inventories/home/group_vars/all.sops.yaml\n    dest: /tmp/values.yml\n'
run_script reads-home-sops "${root}"
expect_fail reads-home-sops "roles/r/tasks/main.yml"

new_root reads-root-sops
put molecule/x/converge.yml $'- name: read root encrypted values\n  hosts: all\n  tasks:\n    - ansible.builtin.include_vars: ../../secrets.sops.yaml\n'
run_script reads-root-sops "${root}"
expect_fail reads-root-sops "molecule/x/converge.yml"

new_root role-sops-ok
put roles/r/tasks/main.yml $'- name: read role fixture\n  ansible.builtin.copy:\n    src: roles/r/files/x.sops.yaml\n    dest: /tmp/x.yml\n'
run_script role-sops-ok "${root}"
expect_ok role-sops-ok

# D. The allowlist matches a whole trimmed line, and never inside the test recipe.
new_root allowlist-rest-checked
put Makefile $'\t@dev/host-wheels.sh && true\n'
run_script allowlist-rest-checked "${root}"
expect_fail allowlist-rest-checked "Makefile" "dev/"

new_root allowlist-in-test-recipe
put Makefile $'test:\n\t@dev/host-wheels.sh\n'
run_script allowlist-in-test-recipe "${root}"
expect_fail allowlist-in-test-recipe "Makefile" "dev/"

# E. Missing inputs and unreadable or binary files fail closed.
new_bare_root missing-makefile
mkdir -p "${root}/molecule"
run_script missing-makefile "${root}"
expect_exit missing-makefile 2

new_bare_root missing-molecule
put Makefile ''
run_script missing-molecule "${root}"
expect_exit missing-molecule 2

if [ "$(id -u)" -eq 0 ]; then
  printf 'SKIP unreadable-file (running as root)\n'
else
  new_root unreadable-file
  put roles/r/tasks/main.yml $'- name: fixture\n  ansible.builtin.debug:\n    msg: ok\n'
  chmod 000 "${root}/roles/r/tasks/main.yml"
  run_script unreadable-file "${root}"
  expect_fail unreadable-file
  chmod 600 "${root}/roles/r/tasks/main.yml"
fi

if [ "$(id -u)" -eq 0 ]; then
  printf 'SKIP unreadable-input (running as root)\n'
else
  new_root unreadable-input
  put roles/r/tasks/main.yml $'- name: fixture\n  ansible.builtin.debug:\n    msg: ok\n'
  chmod 000 "${root}/roles"
  run_script unreadable-input "${root}"
  expect_fail unreadable-input
  chmod 755 "${root}/roles"
fi

new_root binary-file
mkdir -p "${root}/roles/r/tasks"
printf 'a\000b dev/foo.sh\n' > "${root}/roles/r/tasks/main.yml"
run_script binary-file "${root}"
expect_fail binary-file

# F. The list's shape is checked, and the guard fails closed when it is not the one-entry-per-line form.
stub_ok=$'skip_folders=(\n  dev/\n)\nskip_files=(\n  .gitignore\n)\nskip_suffix=.sops.yaml\nskip_suffix_folder=inventories/home/\n'
stub_append="${stub_ok}"$'skip_folders+=(newdir/)\n'
stub_second="${stub_ok}"$'skip_files=(\n  .yamllint\n)\n'
stub_missing=$'skip_folders=(\n  dev/\n)\nskip_suffix=.sops.yaml\nskip_suffix_folder=inventories/home/\n'
stub_one_line=$'skip_folders=(docs/ dev/)\nskip_files=(\n  .gitignore\n)\nskip_suffix=.sops.yaml\nskip_suffix_folder=inventories/home/\n'
stub_suffix_twice="${stub_ok}"$'skip_suffix=.sops.yaml\n'
stub_suffix_quoted=$'skip_folders=(\n  dev/\n)\nskip_files=(\n  .gitignore\n)\nskip_suffix=\'.sops.yaml\'\nskip_suffix_folder=inventories/home/\n'

new_stub_guard list-append "${stub_append}"
new_root list-append
put molecule/x/converge.yml $'- name: fixture\n  hosts: all\n  tasks: []\n'
run_script list-append "${root}"
expect_exit list-append 2

new_stub_guard list-second-assignment "${stub_second}"
new_root list-second-assignment
put molecule/x/converge.yml $'- name: fixture\n  hosts: all\n  tasks: []\n'
run_script list-second-assignment "${root}"
expect_exit list-second-assignment 2

new_stub_guard list-missing "${stub_missing}"
new_root list-missing
put molecule/x/converge.yml $'- name: fixture\n  hosts: all\n  tasks: []\n'
run_script list-missing "${root}"
expect_exit list-missing 2

new_stub_guard list-one-line "${stub_one_line}"
new_root list-one-line
put molecule/x/converge.yml $'- name: fixture\n  hosts: all\n  tasks: []\n'
run_script list-one-line "${root}"
expect_exit list-one-line 2

new_stub_guard list-ok "${stub_ok}"
new_root list-ok
put molecule/x/converge.yml $'- name: read dev script\n  hosts: all\n  tasks:\n    - ansible.builtin.script: ../../dev/foo.sh\n'
run_script list-ok "${root}"
expect_exit list-ok 1

new_stub_guard list-suffix-twice "${stub_suffix_twice}"
new_root list-suffix-twice
put molecule/x/converge.yml $'- name: fixture\n  hosts: all\n  tasks: []\n'
run_script list-suffix-twice "${root}"
expect_exit list-suffix-twice 2

new_stub_guard list-suffix-quoted "${stub_suffix_quoted}"
new_root list-suffix-quoted
put molecule/x/converge.yml $'- name: fixture\n  hosts: all\n  tasks: []\n'
run_script list-suffix-quoted "${root}"
expect_exit list-suffix-quoted 2

new_stub_guard list-ok-clean "${stub_ok}"
new_root list-ok-clean
put molecule/x/converge.yml $'- name: fixture\n  hosts: all\n  tasks: []\n'
run_script list-ok-clean "${root}"
expect_exit list-ok-clean 0

use_script="${script}"

# G. More inputs: CI workflows and collections are scanned too.
new_root reads-in-ci-yml
put .github/workflows/ci.yml $'jobs:\n  lint:\n    steps:\n      - run: dev/setup.sh\n'
run_script reads-in-ci-yml "${root}"
expect_fail reads-in-ci-yml ".github/workflows/ci.yml" "dev/"

new_root reads-in-collections
put collections/ansible_collections/x/y/plugins/z.py $'#!/usr/bin/env python3\nHOOK = ".githooks/pre-commit"\n'
run_script reads-in-collections "${root}"
expect_fail reads-in-collections "collections/ansible_collections/x/y/plugins/z.py" ".githooks/"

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
