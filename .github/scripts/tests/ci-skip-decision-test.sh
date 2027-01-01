#!/usr/bin/env bash
# Tests for .github/scripts/ci-skip-decision.sh: builds one scratch git repository per case in a mktemp -d
# directory (never committed) and checks whether a pull request's changed paths make CI skip or run the molecule
# jobs (issue #65). No network. Every case fails while the script under test is missing.
#
# Usage: .github/scripts/tests/ci-skip-decision-test.sh
# Prints one line per case (PASS <name> or FAIL <name>: <why>) and exits non-zero when any case fails.
set -euo pipefail
export LC_ALL=C GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

test_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${test_dir}/../ci-skip-decision.sh"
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

commit_all() {
  local repo="$1" msg="$2"
  git -C "${repo}" -c user.name="Fixture Author" -c user.email="fixture@example.com" commit -q -m "${msg}"
}

# Creates a fresh scratch repository ${repo} with a base commit on main and a pr branch forked from it. The base
# holds the files the deletion, rename and look-alike cases need.
new_case() {
  repo="${work}/$1"
  mkdir -p "${repo}"
  git init -q -b main "${repo}"
  mkdir -p "${repo}/docs" "${repo}/roles"
  printf 'base\n' > "${repo}/README.md"
  printf 'base\n' > "${repo}/docs/a.md"
  printf 'base\n' > "${repo}/docs/a.yml"
  printf 'base\n' > "${repo}/roles/a.yml"
  printf 'base\n' > "${repo}/Makefile"
  git -C "${repo}" add -A
  commit_all "${repo}" "base"
  git -C "${repo}" checkout -q -b pr
}

write_file() {
  local path="$1" content="$2" dir
  dir="$(dirname "${path}")"
  [ "${dir}" = . ] || mkdir -p "${repo}/${dir}"
  printf '%s' "${content}" > "${repo}/${path}"
}

commit_staged() {
  local msg="$1"
  git -C "${repo}" add -A
  commit_all "${repo}" "${msg}"
}

run_decision() {
  local name="$1" expected="$2"
  shift 2
  if [ ! -f "${script}" ]; then
    record "${name}" 0 "missing ${script}"
    return
  fi
  local out rc=0
  if out="$(cd "${repo}" && bash "${script}" "$@" 2>/dev/null)"; then
    rc=0
  else
    rc=$?
  fi
  if [ "${expected}" = error ]; then
    if [ "${rc}" -eq 0 ]; then
      record "${name}" 0 "expected non-zero exit, got 0 (stdout: ${out})"
    elif [ -n "${out}" ]; then
      record "${name}" 0 "expected empty stdout, got: ${out}"
    else
      record "${name}" 1
    fi
    return
  fi
  if [ "${rc}" -ne 0 ]; then
    record "${name}" 0 "expected ${expected}, rc=${rc} (stdout: ${out})"
  elif [[ "${out}" == *$'\n'* ]]; then
    record "${name}" 0 "expected one line '${expected}', got: ${out}"
  elif [ "${out}" != "${expected}" ]; then
    record "${name}" 0 "expected '${expected}', got '${out}'"
  else
    record "${name}" 1
  fi
}

skip_single_change() {
  local name="$1" path="$2"
  new_case "${name}"
  write_file "${path}" $'changed\n'
  commit_staged "change ${path}"
  run_decision "${name}" skip main pr
}

run_unlisted_single() {
  local name="$1" path="$2"
  new_case "${name}"
  write_file "${path}" $'changed\n'
  commit_staged "change ${path}"
  run_decision "${name}" run main pr
}

# 1. A change to only one allowlisted path skips, for every allowlist entry.
skip_single_change allow-folder-docs docs/note.md
skip_single_change allow-folder-prds prds/17-new.md
skip_single_change allow-folder-claude .claude/settings.json
skip_single_change allow-folder-pi .pi/settings.json
skip_single_change allow-folder-issue-template .github/ISSUE_TEMPLATE/bug.yml
skip_single_change allow-home-host-vars-main inventories/home/host_vars/homeserver/main.yml
skip_single_change allow-home-host-vars-other-host inventories/home/host_vars/other.yml
skip_single_change allow-home-hosts inventories/home/hosts.yml
skip_single_change allow-folder-dev dev/new-tool.sh
skip_single_change allow-folder-dev-nested dev/sub/x.toml
skip_single_change allow-folder-githooks .githooks/pre-commit
skip_single_change allow-file-yamllint .yamllint
skip_single_change allow-file-ansible-lint .ansible-lint
skip_single_change allow-file-gitignore .gitignore
skip_single_change allow-file-preseed bootstrap/preseed.cfg
skip_single_change allow-file-sops-yaml .sops.yaml
skip_single_change allow-file-readme README.md
skip_single_change allow-file-security SECURITY.md
skip_single_change allow-file-license LICENSE
skip_single_change allow-file-notice NOTICE
skip_single_change allow-file-claude CLAUDE.md
skip_single_change allow-file-dot-agent-deck-toml .dot-agent-deck.toml
skip_single_change allow-file-gitleaksignore .gitleaksignore
skip_single_change allow-file-pull-request-template .github/pull_request_template.md
skip_single_change allow-file-codeowners .github/CODEOWNERS
skip_single_change allow-file-coauthor-addresses .github/co-author-addresses.txt
skip_single_change allow-file-renovate-json5 .github/renovate.json5
skip_single_change allow-sops-yaml-root x.sops.yaml
skip_single_change allow-sops-yaml-home inventories/home/x.sops.yaml
skip_single_change allow-sops-yaml-nested inventories/home/host_vars/homeserver/secrets.sops.yaml

# 2. Several allowlisted paths changed together skip.
new_case several-allowlisted
write_file docs/one.md $'one\n'
write_file prds/one.md $'one\n'
write_file .claude/settings.json $'{}\n'
write_file .github/CODEOWNERS $'* @example\n'
write_file inventories/home/host_vars/homeserver/secrets.sops.yaml $'encrypted: fixture\n'
commit_staged "change allowed paths together"
run_decision several-allowlisted skip main pr

# The shape of the maintainer's values pull requests: a host vars file and an encrypted secrets file.
new_case several-home-host-vars
write_file inventories/home/host_vars/homeserver/main.yml $'value: fixture\n'
write_file inventories/home/host_vars/homeserver/secrets.sops.yaml $'encrypted: fixture\n'
commit_staged "change home host vars and encrypted values"
run_decision several-home-host-vars skip main pr

# 3. A deletion of an allowlisted file skips.
new_case delete-allowlisted
git -C "${repo}" rm -q docs/a.md
commit_staged "delete docs/a.md"
run_decision delete-allowlisted skip main pr

# 4. A rename from one allowlisted path to another skips.
new_case rename-allowlisted-to-allowlisted
mkdir -p "${repo}/prds"
git -C "${repo}" mv docs/a.md prds/a.md
commit_staged "rename docs/a.md to prds/a.md"
run_decision rename-allowlisted-to-allowlisted skip main pr

# 5. Allowlisted files whose names hold a space or a newline still skip.
new_case docs-file-with-space
write_file 'docs/a file.md' $'changed\n'
commit_staged "change a docs file with a space"
run_decision docs-file-with-space skip main pr

new_case docs-file-with-newline
write_file $'docs/a\nb.md' $'changed\n'
commit_staged "change a docs file with a newline"
run_decision docs-file-with-newline skip main pr

# 6. Three-dot semantics: the base branch's own commit after the fork does not count.
new_case three-dot-base-advances
git -C "${repo}" checkout -q main
write_file roles/x.yml $'x\n'
commit_staged "base changes roles/x.yml"
git -C "${repo}" checkout -q pr
write_file docs/a.md $'changed\n'
commit_staged "pr changes docs/a.md"
run_decision three-dot-base-advances skip main pr

# 7. One allowlisted path plus one unlisted path runs.
new_case mixed-allowlisted-and-unlisted
write_file docs/a.md $'changed\n'
write_file roles/users/tasks/main.yml $'- name: fixture\n'
commit_staged "change allowed and unlisted paths"
run_decision mixed-allowlisted-and-unlisted run main pr

# One allowlisted home host vars file plus one unlisted path runs.
new_case mixed-home-host-vars-and-stack
write_file inventories/home/host_vars/homeserver/main.yml $'value: fixture\n'
write_file stacks/proxy/compose.yaml $'services: {}\n'
commit_staged "change a home host vars file and a stack"
run_decision mixed-home-host-vars-and-stack run main pr

# 8. An unlisted path alone, and a new unknown top-level file, run.
run_unlisted_single unlisted-path roles/users/tasks/main.yml
run_unlisted_single new-top-level-file newthing.txt

# 9. A rename between an unlisted and an allowlisted path runs in either direction (the destination is a new
# path, so the diff holds both the deletion and the addition).
new_case rename-unlisted-to-allowlisted
git -C "${repo}" mv roles/a.yml docs/new.yml
commit_staged "rename roles/a.yml to docs/new.yml"
run_decision rename-unlisted-to-allowlisted run main pr

new_case rename-allowlisted-to-unlisted
git -C "${repo}" mv docs/a.md roles/new.md
commit_staged "rename docs/a.md to roles/new.md"
run_decision rename-allowlisted-to-unlisted run main pr

# 10. A deletion of an unlisted file runs.
new_case delete-unlisted
git -C "${repo}" rm -q roles/a.yml
commit_staged "delete roles/a.yml"
run_decision delete-unlisted run main pr

# 11. Look-alike paths that must not match the allowlist run.
run_unlisted_single lookalike-docs-old docs-old/a.md
run_unlisted_single lookalike-sub-docs sub/docs/a.md
run_unlisted_single lookalike-readme-bak README.md.bak
run_unlisted_single lookalike-roles-readme roles/README.md
run_unlisted_single lookalike-sops-yaml-j2 x.sops.yaml.j2
run_unlisted_single lookalike-sops-yaml-role-defaults roles/users/defaults/main/x.sops.yaml
run_unlisted_single lookalike-sops-yaml-example-host-vars inventories/example/host_vars/homeserver/x.sops.yaml
run_unlisted_single lookalike-sops-yaml-playbook-group-vars playbooks/group_vars/all.sops.yaml
run_unlisted_single lookalike-sops-yaml-molecule molecule/site/x.sops.yaml
run_unlisted_single lookalike-sops-yaml-ci-fixture .github/scripts/tests/fixtures/x.sops.yaml
run_unlisted_single lookalike-sops-yaml-home-old inventories/home-old/x.sops.yaml
run_unlisted_single lookalike-workflow .github/workflows/ci.yml
run_unlisted_single lookalike-decision-script .github/scripts/ci-skip-decision.sh
run_unlisted_single lookalike-makefile Makefile
run_unlisted_single lookalike-molecule-converge molecule/site/converge.yml
run_unlisted_single lookalike-home-group-vars inventories/home/group_vars/all.yml
run_unlisted_single lookalike-home-other-file inventories/home/other.yml
run_unlisted_single lookalike-home-hosts-bak inventories/home/hosts.yml.bak
run_unlisted_single lookalike-home-hosts-yaml inventories/home/hosts.yaml
run_unlisted_single lookalike-home-host-vars-old inventories/home/host_vars-old/x.yml
run_unlisted_single lookalike-example-host-vars inventories/example/host_vars/homeserver.yml
run_unlisted_single lookalike-example-hosts inventories/example/hosts.yml
run_unlisted_single lookalike-sub-dev roles/dev/x.yml
run_unlisted_single lookalike-dev-old dev-old/x.sh
run_unlisted_single lookalike-githooks-file .githooks-old
run_unlisted_single lookalike-yamllint-yml .yamllint.yml
run_unlisted_single lookalike-yamllint-yaml .yamllint.yaml
run_unlisted_single lookalike-yamllint-nested molecule/site/.yamllint
run_unlisted_single lookalike-ansible-lint-yml .ansible-lint.yml
run_unlisted_single lookalike-ansible-lint-nested roles/.ansible-lint
run_unlisted_single lookalike-gitignore-nested roles/.gitignore
run_unlisted_single lookalike-preseed-bak bootstrap/preseed.cfg.bak
run_unlisted_single lookalike-dev-file dev
run_unlisted_single lookalike-bootstrap-script bootstrap/bootstrap.sh
run_unlisted_single lookalike-bootstrap-requirements bootstrap/requirements-host.txt
run_unlisted_single lookalike-ansible-cfg ansible.cfg
run_unlisted_single lookalike-requirements-yml requirements.yml
run_unlisted_single lookalike-tools-requirements tools/requirements.txt
run_unlisted_single lookalike-mk-lang mk/lang.mk
run_unlisted_single lookalike-other-workflow .github/workflows/security.yml
run_unlisted_single lookalike-ci-script-test .github/scripts/tests/ci-skip-decision-test.sh

# 12. A file whose name contains a newline outside the allowlist runs.
new_case newline-unlisted
write_file $'roles/a\ndocs/b.md' $'changed\n'
commit_staged "change a file with a newline outside the allowlist"
run_decision newline-unlisted run main pr

# 13. An empty change runs.
new_case empty-change
run_decision empty-change run main main

# 14. Wrong argument counts fail with non-zero exit and empty stdout.
new_case error-no-arguments
run_decision error-no-arguments error

new_case error-one-argument
run_decision error-one-argument error main

# 15. Unknown revisions fail with non-zero exit and empty stdout.
new_case error-unknown-head-revision
run_decision error-unknown-head-revision error main no-such-revision

new_case error-unknown-base-revision
run_decision error-unknown-base-revision error no-such-revision main

# 16. Not a git repository fails with non-zero exit and empty stdout.
repo="${work}/not-a-git-repository"
mkdir -p "${repo}"
run_decision error-not-a-git-repository error main pr

# 17. A real merge from main into the PR branch (git merge --no-ff), then main advancing again: main's own
# commits after the fork (roles/x.yml, merged into the PR, and roles/y.yml, not merged) do not count, so a PR
# of only docs/a.md still skips. This tells three-dot from two-dot: main's new tip (with roles/y.yml) is not
# an ancestor of the PR, so a two-dot diff would list roles/y.yml and run, while the three-dot diff from the
# merged main tip lists only docs/a.md.
new_case merge-main-into-branch
git -C "${repo}" checkout -q main
write_file roles/x.yml $'x\n'
commit_staged "base changes roles/x.yml"
git -C "${repo}" checkout -q pr
write_file docs/a.md $'changed\n'
commit_staged "pr changes docs/a.md"
git -C "${repo}" -c user.name="Fixture Author" -c user.email="fixture@example.com" merge -q --no-ff -m "merge main into pr" main
git -C "${repo}" checkout -q main
write_file roles/y.yml $'y\n'
commit_staged "base changes roles/y.yml after the merge"
git -C "${repo}" diff --name-only main pr | grep -x 'roles/y.yml' >/dev/null || record merge-main-into-branch-fixture 0 "git diff --name-only main pr must list roles/y.yml"
run_decision merge-main-into-branch skip main pr

# 18. An evil merge: the merge commit itself changes a tested path (roles/x.yml to content different from
# main's) on top of a PR of only docs/a.md, so the PR must run.
new_case merge-commit-changes-tested-path
git -C "${repo}" checkout -q main
write_file roles/x.yml $'x\n'
commit_staged "base changes roles/x.yml"
git -C "${repo}" checkout -q pr
write_file docs/a.md $'changed\n'
commit_staged "pr changes docs/a.md"
git -C "${repo}" -c user.name="Fixture Author" -c user.email="fixture@example.com" merge -q --no-ff --no-commit main >/dev/null 2>&1
write_file roles/x.yml $'edited during the merge\n'
commit_staged "merge main into pr, editing roles/x.yml"
run_decision merge-commit-changes-tested-path run main pr

# 19. A head with no common history with the base (an orphan branch) fails with non-zero exit and empty stdout.
new_case no-merge-base
git -C "${repo}" checkout -q --orphan orphan
git -C "${repo}" rm -q -rf .
write_file docs/a.md $'orphan\n'
commit_staged "orphan commit"
run_decision no-merge-base error main orphan

printf 'ci-skip-decision-test: %d passed, %d failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
