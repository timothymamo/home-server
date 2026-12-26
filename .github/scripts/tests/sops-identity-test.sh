#!/usr/bin/env bash
# Tests for .github/scripts/sops-identity.sh: builds scratch git repositories and a fake gh in a mktemp -d
# directory (never committed) and checks every rule of the secrets backend's encrypted-files-author check
# (prds/8-secrets-backend.md, CI acceptance criteria). No network: verification and identities come from the
# fake gh's per-case API answers, never from commit metadata or a real signature.
#
# Usage: .github/scripts/tests/sops-identity-test.sh
# Prints one line per case (PASS <name> or FAIL <name>: <why>) and exits non-zero when any case fails.
set -euo pipefail
export LC_ALL=C GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

test_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${test_dir}/../sops-identity.sh"
work="$(mktemp -d)"
fake_bin="${work}/bin"
mkdir -p "${fake_bin}"

# The fake gh answers only the three API calls the script makes, from the case's JSON files, and applies the
# script's own --jq filter with jq, so the script's jq expressions are tested too.
cat > "${fake_bin}/gh" <<'FAKE_GH'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1-}" != "api" ]; then
  echo >&2 "fake gh: only api is supported: $*"
  exit 2
fi
shift
endpoint=""
jq_filter=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --paginate)
      shift
      ;;
    --jq)
      jq_filter="${2-}"
      shift 2
      ;;
    --jq=*)
      jq_filter="${1#--jq=}"
      shift
      ;;
    *)
      if [ -n "${endpoint}" ]; then
        echo >&2 "fake gh: unexpected argument: $1"
        exit 2
      fi
      endpoint="$1"
      shift
      ;;
  esac
done
endpoint="${endpoint%%\?*}"
data="${FAKE_GH_DATA:?FAKE_GH_DATA is not set}"
case "${endpoint}" in
  */pulls/[0-9]*/files)
    source="${data}/files.json"
    ;;
  */pulls/[0-9]*/commits)
    source="${data}/commits.json"
    ;;
  */pulls/[0-9]*)
    source="${data}/pr.json"
    ;;
  *)
    echo >&2 "fake gh: unexpected endpoint: ${endpoint}"
    exit 2
    ;;
esac
[ -f "${source}" ] || {
  echo >&2 "fake gh: missing ${source}"
  exit 2
}
if [ -n "${jq_filter}" ]; then
  jq -r "${jq_filter}" "${source}"
else
  cat "${source}"
fi
FAKE_GH
chmod 0755 "${fake_bin}/gh"

readonly maintainer='timothymamo'
readonly agent='home-server-agents[bot]'
readonly web_flow='web-flow'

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

make_repo() {
  git init -q -b main "$1"
}

commit_all() {
  local repo="$1" msg="$2"
  git -C "${repo}" -c user.name="Fixture Author" -c user.email="fixture@example.com" commit -q -m "${msg}"
  git -C "${repo}" rev-parse HEAD
}

write_commit() {
  local repo="$1" file="$2" content="$3" msg="$4"
  printf '%s' "${content}" > "${repo}/${file}"
  git -C "${repo}" add -- "${file}"
  commit_all "${repo}" "${msg}"
}

set_head() {
  git -C "$1" update-ref refs/remotes/pull/head "$2"
}

json_commit() {
  local sha="$1" author="$2" committer="$3" verified="$4"
  shift 4
  local parents='' parent
  for parent in "$@"; do
    [ -z "${parents}" ] || parents+=','
    parents+="{\"sha\":\"${parent}\"}"
  done
  printf '{"sha":"%s","author":{"login":"%s"},"committer":{"login":"%s"},"commit":{"verification":{"verified":%s}},"parents":[%s]}' \
    "${sha}" "${author}" "${committer}" "${verified}" "${parents}"
}

json_file() {
  printf '{"filename":"%s","previous_filename":"%s","status":"%s"}' "$1" "$2" "$3"
}

write_pr() {
  printf '{"user":{"login":"%s"},"head":{"sha":"%s"},"commits":%s}\n' "$2" "$3" "$4" > "$1/pr.json"
}

write_files() {
  local data="$1"
  shift
  local first=1 item
  {
    printf '['
    for item in "$@"; do
      [ "${first}" -eq 1 ] || printf ','
      first=0
      printf '%s' "${item}"
    done
    printf ']\n'
  } > "${data}/files.json"
}

write_commits() {
  local data="$1"
  shift
  local first=1 item
  {
    printf '['
    for item in "$@"; do
      [ "${first}" -eq 1 ] || printf ','
      first=0
      printf '%s' "${item}"
    done
    printf ']\n'
  } > "${data}/commits.json"
}

run_case() {
  local repo="$1" data="$2" head="$3" expected="$4" name="$5" token="${6-}"
  local out rc=0
  if out="$(
    cd "${repo}" &&
      PATH="${fake_bin}:${PATH}" \
      FAKE_GH_DATA="${data}" \
      REPO="example/home-server" \
      PR_NUMBER="1" \
      HEAD_SHA="${head}" \
      GH_TOKEN="changeme" \
      bash "${script}" 2>&1
  )"; then
    rc=0
  else
    rc=$?
  fi
  if [ "${expected}" = accept ]; then
    if [ "${rc}" -eq 0 ]; then
      record "${name}" 1
    else
      record "${name}" 0 "expected accept, rc=${rc}: ${out}"
    fi
  elif [ "${rc}" -eq 0 ]; then
    record "${name}" 0 "expected reject, accepted: ${out}"
  elif [ -n "${token}" ] && [[ "${out}" != *"${token}"* ]]; then
    record "${name}" 0 "expected reject naming ${token}, got: ${out}"
  else
    record "${name}" 1
  fi
}

new_case() {
  repo="${work}/${1}-repo"
  data="${work}/${1}-data"
  mkdir -p "${data}"
  make_repo "${repo}"
}

# 1. A pull request that touches no encrypted file passes, whoever opened it and however it was committed.
new_case no-encrypted-file
base="$(write_commit "${repo}" app.yaml $'base\n' "base")"
git -C "${repo}" checkout -q -b pr "${base}"
head="$(write_commit "${repo}" app.yaml $'changed\n' "change app")"
set_head "${repo}" "${head}"
write_pr "${data}" "${agent}" "${head}" 1
write_files "${data}" "$(json_file app.yaml '' modified)"
write_commits "${data}" "$(json_commit "${head}" "${agent}" "${agent}" false "${base}")"
run_case "${repo}" "${data}" "${head}" accept no-encrypted-file

# 2. An agent's pull request adding an encrypted file fails.
new_case agent-adds-encrypted
base="$(write_commit "${repo}" app.yaml $'base\n' "base")"
git -C "${repo}" checkout -q -b pr "${base}"
head="$(write_commit "${repo}" x.sops.yaml $'value: YWJj\n' "add secret")"
set_head "${repo}" "${head}"
write_pr "${data}" "${agent}" "${head}" 1
write_files "${data}" "$(json_file x.sops.yaml '' added)"
write_commits "${data}" "$(json_commit "${head}" "${agent}" "${agent}" false "${base}")"
run_case "${repo}" "${data}" "${head}" reject agent-adds-encrypted

# 3. The maintainer's pull request, every touching commit verified and made by the maintainer, passes.
new_case maintainer-verified
base="$(write_commit "${repo}" secrets.sops.yaml $'value: v1\n' "base")"
git -C "${repo}" checkout -q -b pr "${base}"
head="$(write_commit "${repo}" secrets.sops.yaml $'value: v2\n' "change secret")"
set_head "${repo}" "${head}"
write_pr "${data}" "${maintainer}" "${head}" 1
write_files "${data}" "$(json_file secrets.sops.yaml '' modified)"
write_commits "${data}" "$(json_commit "${head}" "${maintainer}" "${maintainer}" true "${base}")"
run_case "${repo}" "${data}" "${head}" accept maintainer-verified

# 4. The maintainer's pull request with an unverified touching commit fails.
new_case maintainer-unverified
base="$(write_commit "${repo}" secrets.sops.yaml $'value: v1\n' "base")"
git -C "${repo}" checkout -q -b pr "${base}"
head="$(write_commit "${repo}" secrets.sops.yaml $'value: v2\n' "change secret")"
set_head "${repo}" "${head}"
write_pr "${data}" "${maintainer}" "${head}" 1
write_files "${data}" "$(json_file secrets.sops.yaml '' modified)"
write_commits "${data}" "$(json_commit "${head}" "${maintainer}" "${maintainer}" false "${base}")"
run_case "${repo}" "${data}" "${head}" reject maintainer-unverified

# 5. An agent's pull request whose branch merges main cleanly (local, unverified) passes: the merge takes main's
#    blob unchanged, so no commit adds encrypted content of its own and the net diff names no encrypted file.
new_case agent-clean-merge-local
base="$(write_commit "${repo}" secrets.sops.yaml $'value: v1\n' "base")"
base="$(write_commit "${repo}" app.yaml $'base\n' "base app")"
git -C "${repo}" checkout -q -b pr "${base}"
branch_commit="$(write_commit "${repo}" app.yaml $'branch\n' "branch app")"
git -C "${repo}" checkout -q main
main_commit="$(write_commit "${repo}" secrets.sops.yaml $'value: v2\n' "main secret")"
git -C "${repo}" checkout -q pr
git -C "${repo}" -c user.name="Fixture Author" -c user.email="fixture@example.com" merge -q --no-ff --no-edit main
head="$(git -C "${repo}" rev-parse HEAD)"
set_head "${repo}" "${head}"
write_pr "${data}" "${agent}" "${head}" 2
write_files "${data}" "$(json_file app.yaml '' modified)"
write_commits "${data}" \
  "$(json_commit "${branch_commit}" "${agent}" "${agent}" false "${base}")" \
  "$(json_commit "${head}" "${agent}" "${agent}" false "${branch_commit}" "${main_commit}")"
run_case "${repo}" "${data}" "${head}" accept agent-clean-merge-local

# 6. The same via a web-flow "Update branch" merge committed by web-flow with the agent as author passes.
new_case agent-web-flow-update-branch
base="$(write_commit "${repo}" secrets.sops.yaml $'value: v1\n' "base")"
base="$(write_commit "${repo}" app.yaml $'base\n' "base app")"
git -C "${repo}" checkout -q -b pr "${base}"
branch_commit="$(write_commit "${repo}" app.yaml $'branch\n' "branch app")"
git -C "${repo}" checkout -q main
main_commit="$(write_commit "${repo}" secrets.sops.yaml $'value: v2\n' "main secret")"
git -C "${repo}" checkout -q pr
git -C "${repo}" -c user.name="Fixture Author" -c user.email="fixture@example.com" merge -q --no-ff --no-edit main
head="$(git -C "${repo}" rev-parse HEAD)"
set_head "${repo}" "${head}"
write_pr "${data}" "${agent}" "${head}" 2
write_files "${data}" "$(json_file app.yaml '' modified)"
write_commits "${data}" \
  "$(json_commit "${branch_commit}" "${agent}" "${agent}" false "${base}")" \
  "$(json_commit "${head}" "${agent}" "${web_flow}" true "${branch_commit}" "${main_commit}")"
run_case "${repo}" "${data}" "${head}" accept agent-web-flow-update-branch

# 7. An agent's pull request with an evil merge whose encrypted blob differs from every parent fails.
new_case agent-evil-merge
base="$(write_commit "${repo}" secrets.sops.yaml $'value: v1\n' "base")"
base="$(write_commit "${repo}" app.yaml $'base\n' "base app")"
git -C "${repo}" checkout -q -b pr "${base}"
branch_commit="$(write_commit "${repo}" app.yaml $'branch\n' "branch app")"
git -C "${repo}" checkout -q main
main_commit="$(write_commit "${repo}" secrets.sops.yaml $'value: v2\n' "main secret")"
git -C "${repo}" checkout -q pr
git -C "${repo}" -c user.name="Fixture Author" -c user.email="fixture@example.com" merge -q --no-ff --no-commit main >/dev/null 2>&1
printf '%s' $'value: evil\n' > "${repo}/secrets.sops.yaml"
git -C "${repo}" add -- secrets.sops.yaml
head="$(commit_all "${repo}" "evil merge")"
set_head "${repo}" "${head}"
write_pr "${data}" "${agent}" "${head}" 2
write_files "${data}" "$(json_file app.yaml '' modified)" "$(json_file secrets.sops.yaml '' modified)"
write_commits "${data}" \
  "$(json_commit "${branch_commit}" "${agent}" "${agent}" false "${base}")" \
  "$(json_commit "${head}" "${agent}" "${agent}" false "${branch_commit}" "${main_commit}")"
run_case "${repo}" "${data}" "${head}" reject agent-evil-merge

# 8. An agent's pull request that changes an encrypted file and reverts it (net diff empty) fails.
new_case agent-change-then-revert
base="$(write_commit "${repo}" secrets.sops.yaml $'value: v1\n' "base")"
git -C "${repo}" checkout -q -b pr "${base}"
change_commit="$(write_commit "${repo}" secrets.sops.yaml $'value: temp\n' "change secret")"
head="$(write_commit "${repo}" secrets.sops.yaml $'value: v1\n' "revert secret")"
set_head "${repo}" "${head}"
write_pr "${data}" "${agent}" "${head}" 2
write_files "${data}"
write_commits "${data}" \
  "$(json_commit "${change_commit}" "${agent}" "${agent}" false "${base}")" \
  "$(json_commit "${head}" "${agent}" "${agent}" false "${change_commit}")"
run_case "${repo}" "${data}" "${head}" reject agent-change-then-revert

# 9. A rollback: the agent's merge takes an old main commit's older encrypted blob, so the pull request's net
#    diff names the encrypted file, and it fails.
new_case agent-rollback-merge
old_main="$(write_commit "${repo}" secrets.sops.yaml $'value: v1\n' "old main")"
current_main="$(write_commit "${repo}" secrets.sops.yaml $'value: v2\n' "current main")"
git -C "${repo}" checkout -q -b pr "${current_main}"
branch_commit="$(write_commit "${repo}" app.yaml $'branch\n' "branch app")"
git -C "${repo}" checkout -q "${old_main}" -- secrets.sops.yaml
git -C "${repo}" add -- secrets.sops.yaml
tree="$(git -C "${repo}" write-tree)"
head="$(git -C "${repo}" -c user.name="Fixture Author" -c user.email="fixture@example.com" \
  commit-tree "${tree}" -p "${branch_commit}" -p "${old_main}" -m "rollback merge")"
set_head "${repo}" "${head}"
write_pr "${data}" "${agent}" "${head}" 2
write_files "${data}" "$(json_file app.yaml '' modified)" "$(json_file secrets.sops.yaml '' modified)"
write_commits "${data}" \
  "$(json_commit "${branch_commit}" "${agent}" "${agent}" false "${current_main}")" \
  "$(json_commit "${head}" "${agent}" "${agent}" false "${branch_commit}" "${old_main}")"
run_case "${repo}" "${data}" "${head}" reject agent-rollback-merge

# 10. An agent's rename and deletion of an encrypted file both fail.
new_case agent-rename-encrypted
base="$(write_commit "${repo}" old.sops.yaml $'value: v1\n' "base")"
git -C "${repo}" checkout -q -b pr "${base}"
git -C "${repo}" mv old.sops.yaml new.sops.yaml
head="$(commit_all "${repo}" "rename secret")"
set_head "${repo}" "${head}"
write_pr "${data}" "${agent}" "${head}" 1
write_files "${data}" "$(json_file new.sops.yaml old.sops.yaml renamed)"
write_commits "${data}" "$(json_commit "${head}" "${agent}" "${agent}" false "${base}")"
run_case "${repo}" "${data}" "${head}" reject agent-rename-encrypted

new_case agent-delete-encrypted
base="$(write_commit "${repo}" x.sops.yaml $'value: v1\n' "base")"
git -C "${repo}" checkout -q -b pr "${base}"
git -C "${repo}" rm -q x.sops.yaml
head="$(commit_all "${repo}" "delete secret")"
set_head "${repo}" "${head}"
write_pr "${data}" "${agent}" "${head}" 1
write_files "${data}" "$(json_file x.sops.yaml '' removed)"
write_commits "${data}" "$(json_commit "${head}" "${agent}" "${agent}" false "${base}")"
run_case "${repo}" "${data}" "${head}" reject agent-delete-encrypted

# 11. More than the 250 commits the API lists fails closed, never checked in part.
new_case more-than-250-commits
base="$(write_commit "${repo}" app.yaml $'base\n' "base")"
git -C "${repo}" checkout -q -b pr "${base}"
head="$(write_commit "${repo}" app.yaml $'changed\n' "change app")"
set_head "${repo}" "${head}"
write_pr "${data}" "${agent}" "${head}" 251
run_case "${repo}" "${data}" "${head}" reject more-than-250-commits 250

# 12. The maintainer's pull request with a web-flow merge that brings main's encrypted blob in unchanged passes.
new_case maintainer-web-flow-merge
base="$(write_commit "${repo}" secrets.sops.yaml $'value: v1\n' "base")"
base="$(write_commit "${repo}" app.yaml $'base\n' "base app")"
git -C "${repo}" checkout -q -b pr "${base}"
branch_commit="$(write_commit "${repo}" app.yaml $'branch\n' "branch app")"
git -C "${repo}" checkout -q main
main_commit="$(write_commit "${repo}" secrets.sops.yaml $'value: v2\n' "main secret")"
git -C "${repo}" checkout -q pr
git -C "${repo}" -c user.name="Fixture Author" -c user.email="fixture@example.com" merge -q --no-ff --no-edit main
head="$(git -C "${repo}" rev-parse HEAD)"
set_head "${repo}" "${head}"
write_pr "${data}" "${maintainer}" "${head}" 2
write_files "${data}" "$(json_file app.yaml '' modified)"
write_commits "${data}" \
  "$(json_commit "${branch_commit}" "${maintainer}" "${maintainer}" true "${base}")" \
  "$(json_commit "${head}" "${maintainer}" "${web_flow}" true "${branch_commit}" "${main_commit}")"
run_case "${repo}" "${data}" "${head}" accept maintainer-web-flow-merge

printf 'sops-identity-test: %d passed, %d failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
