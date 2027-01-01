#!/usr/bin/env bash
# Tests for .githooks/pre-commit: commits on main are refused, and on another branch a staged *.sops.yaml with
# a plain value is refused by .github/scripts/sops-encrypted-values.sh while a correctly shaped one is
# accepted; a commit staging no *.sops.yaml is accepted even with unstaged and untracked bad ones.
#
# Hook layout decision: the hook finds the values script through the repository being committed to, relative
# to `git rev-parse --show-toplevel` (`<toplevel>/.github/scripts/sops-encrypted-values.sh`). That keeps the
# hook simple and uses the committed-to repository's own script. The test therefore builds each scratch
# repository with copies of the worktree's .githooks/pre-commit and
# .github/scripts/sops-encrypted-values.sh and sets core.hooksPath to the scratch repository's copied
# .githooks, so the hook that runs is the worktree's copy and the script it runs is the scratch repository's.
#
# Usage: .github/scripts/tests/pre-commit-hook-test.sh
# Prints one line per case (PASS <name> or FAIL <name>: <why>) and exits non-zero when any case fails.
set -euo pipefail
export LC_ALL=C GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

test_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${test_dir}/../../.." && pwd)"
hook_src="${repo_root}/.githooks/pre-commit"
values_src="${repo_root}/.github/scripts/sops-encrypted-values.sh"
work="$(mktemp -d)"
# Remove the scratch folder however the script ends; a signal exits through the EXIT trap too.
trap 'rm -rf -- "${work}"' EXIT
trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM

readonly enc='ENC[AES256_GCM,data:YWJj,iv:YWJj,tag:YWJj,type:str]'
readonly age_recipient='age1aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
readonly valid_sops=$'admin_password: '"${enc}"$'\nsops:\n    age:\n        - recipient: '"${age_recipient}"$'\n          enc: |\n            -----BEGIN AGE ENCRYPTED FILE-----\n            YWJj\n            -----END AGE ENCRYPTED FILE-----\n    unencrypted_suffix: _unencrypted\n    lastmodified: "2020-01-01T00:00:00Z"\n    mac: '"${enc}"$'\n    version: 3.9.1\n'
readonly plain_sops=$'db_password: changeme\n'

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

run_git() {
  local repo="$1"
  shift
  git -C "${repo}" "$@"
}

new_repo() {
  local name="$1"
  repo="${work}/${name}"
  git init -q -b main "${repo}"
  run_git "${repo}" config user.name "Fixture Author"
  run_git "${repo}" config user.email "fixture@example.com"
  printf 'base\n' > "${repo}/app.txt"
  run_git "${repo}" add -- app.txt
  run_git "${repo}" commit -q -m base
  mkdir -p "${repo}/.githooks" "${repo}/.github/scripts"
  cp "${hook_src}" "${repo}/.githooks/pre-commit"
  cp "${values_src}" "${repo}/.github/scripts/sops-encrypted-values.sh"
  chmod 0755 "${repo}/.githooks/pre-commit" "${repo}/.github/scripts/sops-encrypted-values.sh"
  run_git "${repo}" config core.hooksPath "${repo}/.githooks"
}

commit_rc=0
commit_out=''
run_commit() {
  local repo="$1" message="$2"
  if commit_out="$(git -C "${repo}" commit -m "${message}" 2>&1)"; then
    commit_rc=0
  else
    commit_rc=$?
  fi
}

# 1. A commit on main is still refused, whether or not an encrypted file is staged, and leaves HEAD unchanged.
new_repo main-refused
head_before="$(run_git "${repo}" rev-parse HEAD)"
printf 'change\n' > "${repo}/app.txt"
run_git "${repo}" add -- app.txt
run_commit "${repo}" "commit on main"
head_after="$(run_git "${repo}" rev-parse HEAD)"
if [ "${commit_rc}" -ne 0 ] && [ "${head_after}" = "${head_before}" ] &&
  [[ "${commit_out}" == *"commits on main are not allowed"* ]]; then
  record main-refused 1
else
  record main-refused 0 \
    "rc=${commit_rc}, head ${head_before} -> ${head_after}, output: ${commit_out}"
fi

# 2. On another branch a staged *.sops.yaml with a plain value is refused by the values script, naming the
#    file, and the commit is not made.
new_repo staged-plain-refused
run_git "${repo}" checkout -q -b topic
head_before="$(run_git "${repo}" rev-parse HEAD)"
printf '%s' "${plain_sops}" > "${repo}/secrets.sops.yaml"
run_git "${repo}" add -- secrets.sops.yaml
run_commit "${repo}" "plain secret"
head_after="$(run_git "${repo}" rev-parse HEAD)"
if [ "${commit_rc}" -ne 0 ] && [ "${head_after}" = "${head_before}" ] &&
  [[ "${commit_out}" == *"sops-encrypted-values"* ]] &&
  [[ "${commit_out}" == *"secrets.sops.yaml"* ]]; then
  record staged-plain-refused 1
else
  record staged-plain-refused 0 \
    "rc=${commit_rc}, head ${head_before} -> ${head_after}, output: ${commit_out}"
fi

# 3. On another branch a staged correctly shaped *.sops.yaml is accepted.
new_repo staged-valid-accepted
run_git "${repo}" checkout -q -b topic
head_before="$(run_git "${repo}" rev-parse HEAD)"
printf '%s' "${valid_sops}" > "${repo}/secrets.sops.yaml"
run_git "${repo}" add -- secrets.sops.yaml
run_commit "${repo}" "add encrypted secret"
head_after="$(run_git "${repo}" rev-parse HEAD)"
if [ "${commit_rc}" -eq 0 ] && [ "${head_after}" != "${head_before}" ]; then
  record staged-valid-accepted 1
else
  record staged-valid-accepted 0 \
    "rc=${commit_rc}, head ${head_before} -> ${head_after}, output: ${commit_out}"
fi

# 4. A commit staging no *.sops.yaml is accepted even while a tracked *.sops.yaml has a plain unstaged change
#    and an untracked plain *.sops.yaml sits in the working tree: the check looks only at staged files.
new_repo no-staged-sops-accepted
run_git "${repo}" checkout -q -b topic
printf '%s' "${valid_sops}" > "${repo}/secrets.sops.yaml"
run_git "${repo}" add -- secrets.sops.yaml
run_commit "${repo}" "add encrypted secret"
printf '%s' "${plain_sops}" > "${repo}/secrets.sops.yaml"
printf '%s' "${plain_sops}" > "${repo}/untracked.sops.yaml"
printf 'change\n' >> "${repo}/app.txt"
run_git "${repo}" add -- app.txt
head_before="$(run_git "${repo}" rev-parse HEAD)"
run_commit "${repo}" "change app only"
head_after="$(run_git "${repo}" rev-parse HEAD)"
if [ "${commit_rc}" -eq 0 ] && [ "${head_after}" != "${head_before}" ] &&
  [ "$(run_git "${repo}" status --porcelain -- untracked.sops.yaml)" = "?? untracked.sops.yaml" ] &&
  [ "$(run_git "${repo}" status --porcelain -- secrets.sops.yaml)" = " M secrets.sops.yaml" ]; then
  record no-staged-sops-accepted 1
else
  record no-staged-sops-accepted 0 \
    "rc=${commit_rc}, head ${head_before} -> ${head_after}, output: ${commit_out}, status: $(run_git "${repo}" status --porcelain)"
fi

printf 'pre-commit-hook-test: %d passed, %d failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
