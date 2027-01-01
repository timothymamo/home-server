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
# Remove the scratch folder however the script ends; a signal exits through the EXIT trap too.
trap 'rm -rf -- "${work}"' EXIT
trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM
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
last_out=''
last_rc=0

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
  last_out="${out}"
  last_rc="${rc}"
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

# 9a. A criss-cross history: the base tip merges two ancestors X (newer encrypted blob) and Y (older blob),
#     and the pull request's head merges X and Y taking Y's older blob back. GitHub's file list, computed
#     against one merge base (Y), names no encrypted file, and the merge takes its blob unchanged from Y, so
#     no commit introduces content against all of its parents. The check must still compare the head's
#     encrypted blobs with the base tip and every merge-base result and fail.
new_case criss-cross-older-blob
root="$(write_commit "${repo}" secrets.sops.yaml $'value: v1\n' "root")"
root="$(write_commit "${repo}" app.yaml $'root\n' "root app")"
git -C "${repo}" checkout -q -b x "${root}"
x_commit="$(write_commit "${repo}" secrets.sops.yaml $'value: v2\n' "newer secret")"
git -C "${repo}" checkout -q -b y "${root}"
y_commit="$(write_commit "${repo}" app.yaml $'y\n' "y app")"
git -C "${repo}" checkout -q x
git -C "${repo}" checkout -q y -- app.yaml
base_tree="$(git -C "${repo}" write-tree)"
base="$(git -C "${repo}" -c user.name="Fixture Author" -c user.email="fixture@example.com" \
  commit-tree "${base_tree}" -p "${x_commit}" -p "${y_commit}" -m "base merge")"
git -C "${repo}" update-ref refs/heads/main "${base}"
head_tree="$(git -C "${repo}" rev-parse "${y_commit}^{tree}")"
head="$(git -C "${repo}" -c user.name="Fixture Author" -c user.email="fixture@example.com" \
  commit-tree "${head_tree}" -p "${x_commit}" -p "${y_commit}" -m "pr merge with older blob")"
git -C "${repo}" checkout -q -f -b pr "${head}"
set_head "${repo}" "${head}"
write_pr "${data}" "${agent}" "${head}" 1
write_files "${data}" "$(json_file app.yaml '' modified)"
write_commits "${data}" "$(json_commit "${head}" "${agent}" "${agent}" false "${x_commit}" "${y_commit}")"
run_case "${repo}" "${data}" "${head}" reject criss-cross-older-blob

# 9b. A maintainer-opened pull request with a pure rollback merge: the net diff names an encrypted file, but
#     no commit introduces content against all of its parents. The rollback merge commit must itself have been
#     made and signed by the maintainer; made by another writer or unverified, it fails; made by the verified
#     maintainer, it passes.
make_rollback_case() {
  local name="$1" merge_author="$2" merge_committer="$3" merge_verified="$4"
  local old_main current_main branch_commit tree
  new_case "${name}"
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
  write_pr "${data}" "${maintainer}" "${head}" 2
  write_files "${data}" "$(json_file app.yaml '' modified)" "$(json_file secrets.sops.yaml '' modified)"
  write_commits "${data}" \
    "$(json_commit "${branch_commit}" "${maintainer}" "${maintainer}" true "${current_main}")" \
    "$(json_commit "${head}" "${merge_author}" "${merge_committer}" "${merge_verified}" \
      "${branch_commit}" "${old_main}")"
}
make_rollback_case maintainer-rollback-other-writer "${agent}" "${agent}" false
run_case "${repo}" "${data}" "${head}" reject maintainer-rollback-other-writer
make_rollback_case maintainer-rollback-unverified "${maintainer}" "${maintainer}" false
run_case "${repo}" "${data}" "${head}" reject maintainer-rollback-unverified
make_rollback_case maintainer-rollback-made-by-maintainer "${maintainer}" "${maintainer}" true
run_case "${repo}" "${data}" "${head}" accept maintainer-rollback-made-by-maintainer

# 9c. A clean merge whose encrypted files match the base tip stays exempt, whoever made it and however signed:
#     the net diff names no encrypted file and the head matches main's blob.
new_case clean-merge-matches-base-tip-by-anyone
base="$(write_commit "${repo}" secrets.sops.yaml $'value: v1\n' "base")"
base="$(write_commit "${repo}" app.yaml $'base\n' "base app")"
git -C "${repo}" checkout -q -b pr "${base}"
branch_commit="$(write_commit "${repo}" app.yaml $'branch\n' "branch app")"
git -C "${repo}" checkout -q main
main_commit="$(write_commit "${repo}" secrets.sops.yaml $'value: v2\n' "main secret")"
git -C "${repo}" checkout -q pr
git -C "${repo}" -c user.name="Fixture Author" -c user.email="fixture@example.com" \
  merge -q --no-ff --no-edit main
head="$(git -C "${repo}" rev-parse HEAD)"
set_head "${repo}" "${head}"
write_pr "${data}" "${maintainer}" "${head}" 2
write_files "${data}" "$(json_file app.yaml '' modified)"
write_commits "${data}" \
  "$(json_commit "${branch_commit}" "${agent}" "${agent}" false "${base}")" \
  "$(json_commit "${head}" "${agent}" "${agent}" false "${branch_commit}" "${main_commit}")"
run_case "${repo}" "${data}" "${head}" accept clean-merge-matches-base-tip-by-anyone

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

# 13. A web-flow commit that introduces encrypted content (an edit on GitHub, the contents API) fails, whoever
#     GitHub maps its author to: the agent, and the maintainer on the maintainer's own pull request.
make_web_flow_case() {
  local name="$1" pr_author="$2" commit_author="$3"
  new_case "${name}"
  base="$(write_commit "${repo}" secrets.sops.yaml $'value: v1\n' "base")"
  git -C "${repo}" checkout -q -b pr "${base}"
  head="$(write_commit "${repo}" secrets.sops.yaml $'value: v2\n' "edit on GitHub")"
  set_head "${repo}" "${head}"
  write_pr "${data}" "${pr_author}" "${head}" 1
  write_files "${data}" "$(json_file secrets.sops.yaml '' modified)"
  write_commits "${data}" "$(json_commit "${head}" "${commit_author}" "${web_flow}" true "${base}")"
}
make_web_flow_case agent-web-flow-introduces "${agent}" "${agent}"
run_case "${repo}" "${data}" "${head}" reject agent-web-flow-introduces web-flow
make_web_flow_case maintainer-web-flow-introduces "${maintainer}" "${maintainer}"
run_case "${repo}" "${data}" "${head}" reject maintainer-web-flow-introduces web-flow

# 14. Octopus merges: one that takes each encrypted file unchanged from one of its three parents passes; one
#     whose encrypted blob differs from all three fails.
make_octopus_case() {
  local name="$1" evil="$2"
  local branch_commit side_commit main_commit tree
  new_case "${name}"
  base="$(write_commit "${repo}" secrets.sops.yaml $'value: v1\n' "base")"
  base="$(write_commit "${repo}" app.yaml $'base\n' "base app")"
  git -C "${repo}" checkout -q -b side "${base}"
  side_commit="$(write_commit "${repo}" side.yaml $'side\n' "side")"
  git -C "${repo}" checkout -q -b pr "${base}"
  branch_commit="$(write_commit "${repo}" app.yaml $'branch\n' "branch app")"
  git -C "${repo}" checkout -q main
  main_commit="$(write_commit "${repo}" secrets.sops.yaml $'value: v2\n' "main secret")"
  git -C "${repo}" checkout -q pr
  git -C "${repo}" checkout -q "${side_commit}" -- side.yaml
  git -C "${repo}" checkout -q "${main_commit}" -- secrets.sops.yaml
  if [ "${evil}" = 1 ]; then
    printf '%s' $'value: evil\n' > "${repo}/secrets.sops.yaml"
    git -C "${repo}" add -- secrets.sops.yaml
  fi
  tree="$(git -C "${repo}" write-tree)"
  head="$(git -C "${repo}" -c user.name="Fixture Author" -c user.email="fixture@example.com" \
    commit-tree "${tree}" -p "${branch_commit}" -p "${side_commit}" -p "${main_commit}" -m "octopus merge")"
  set_head "${repo}" "${head}"
  write_pr "${data}" "${agent}" "${head}" 3
  if [ "${evil}" = 1 ]; then
    write_files "${data}" "$(json_file app.yaml '' modified)" "$(json_file side.yaml '' added)" \
      "$(json_file secrets.sops.yaml '' modified)"
  else
    write_files "${data}" "$(json_file app.yaml '' modified)" "$(json_file side.yaml '' added)"
  fi
  write_commits "${data}" \
    "$(json_commit "${branch_commit}" "${agent}" "${agent}" false "${base}")" \
    "$(json_commit "${side_commit}" "${agent}" "${agent}" false "${base}")" \
    "$(json_commit "${head}" "${agent}" "${agent}" false "${branch_commit}" "${side_commit}" "${main_commit}")"
}
make_octopus_case agent-octopus-clean 0
run_case "${repo}" "${data}" "${head}" accept agent-octopus-clean
make_octopus_case agent-octopus-evil 1
run_case "${repo}" "${data}" "${head}" reject agent-octopus-evil

# 15. A merge that introduces encrypted content fails even when the file list names no encrypted file (the list
#     is GitHub's, against one merge base; the commits are read from git).
new_case agent-evil-merge-unlisted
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
write_files "${data}" "$(json_file app.yaml '' modified)"
write_commits "${data}" \
  "$(json_commit "${branch_commit}" "${agent}" "${agent}" false "${base}")" \
  "$(json_commit "${head}" "${agent}" "${agent}" false "${branch_commit}" "${main_commit}")"
run_case "${repo}" "${data}" "${head}" reject agent-evil-merge-unlisted

# 16. The maintainer's pull request whose signed commit adds b.sops.yaml, and into which another writer pushed a
#     rollback merge of a.sops.yaml back to an older main blob: the merge is not clean (its other parent changed
#     a.sops.yaml against the merge base of its parents, and the older blob is not the base tip's), so it sits in
#     changing rather than being exempt, and it must be the verified maintainer's too; it fails.
new_case maintainer-introduces-and-other-writer-rollback
old_main="$(write_commit "${repo}" a.sops.yaml $'value: v1\n' "old main")"
current_main="$(write_commit "${repo}" a.sops.yaml $'value: v2\n' "current main")"
git -C "${repo}" checkout -q -b pr "${current_main}"
branch_commit="$(write_commit "${repo}" b.sops.yaml $'value: b1\n' "maintainer secret")"
git -C "${repo}" checkout -q "${old_main}" -- a.sops.yaml
git -C "${repo}" add -- a.sops.yaml
tree="$(git -C "${repo}" write-tree)"
head="$(git -C "${repo}" -c user.name="Fixture Author" -c user.email="fixture@example.com" \
  commit-tree "${tree}" -p "${branch_commit}" -p "${old_main}" -m "rollback merge")"
set_head "${repo}" "${head}"
write_pr "${data}" "${maintainer}" "${head}" 2
write_files "${data}" "$(json_file a.sops.yaml '' modified)" "$(json_file b.sops.yaml '' added)"
write_commits "${data}" \
  "$(json_commit "${branch_commit}" "${maintainer}" "${maintainer}" true "${current_main}")" \
  "$(json_commit "${head}" "${agent}" "${agent}" false "${branch_commit}" "${old_main}")"
run_case "${repo}" "${data}" "${head}" reject maintainer-introduces-and-other-writer-rollback

# 17. The maintainer's pull request with two verified touching commits (v1 -> v2 -> v3) and no replay passes.
new_case maintainer-pr-two-verified-commits
base="$(write_commit "${repo}" secrets.sops.yaml $'value: v1\n' "base")"
git -C "${repo}" checkout -q -b pr "${base}"
m1="$(write_commit "${repo}" secrets.sops.yaml $'value: v2\n' "change secret")"
head="$(write_commit "${repo}" secrets.sops.yaml $'value: v3\n' "change secret again")"
set_head "${repo}" "${head}"
write_pr "${data}" "${maintainer}" "${head}" 2
write_files "${data}" "$(json_file secrets.sops.yaml '' modified)"
write_commits "${data}" \
  "$(json_commit "${m1}" "${maintainer}" "${maintainer}" true "${base}")" \
  "$(json_commit "${head}" "${maintainer}" "${maintainer}" true "${m1}")"
run_case "${repo}" "${data}" "${head}" accept maintainer-pr-two-verified-commits
if [ "${last_rc}" -eq 0 ] && [[ "${last_out}" == *"${m1}"* && "${last_out}" == *"${head}"* ]]; then
  record accepted-touching-commit-shas-printed 1
else
  record accepted-touching-commit-shas-printed 0 \
    "expected an accepted run naming ${m1} and ${head} (rc=${last_rc}): ${last_out}"
fi

# 18. A replay of a superseded encrypted blob on the maintainer's pull request: after M1 (v1 -> v2) and M2
#     (v2 -> v3), both verified and made by the maintainer, a merge with parents M2 and M1 that takes M1's tree
#     brings v2 back. The merge is not clean: v2 is not the base tip's blob (v1) and the other parent changed the
#     file against the merge base of the parents (v3 against M1's v2), so it sits in changing and must be the
#     verified maintainer's too; another writer's merge in either parent order, and the maintainer's unverified
#     merge, all fail.
make_replay_case() {
  local name="$1" merge_author="$2" merge_committer="$3" merge_verified="$4" parent_order="${5:-m2-m1}"
  local base m1 m2 tree p_first p_second
  new_case "${name}"
  base="$(write_commit "${repo}" secrets.sops.yaml $'value: v1\n' "base")"
  git -C "${repo}" checkout -q -b pr "${base}"
  m1="$(write_commit "${repo}" secrets.sops.yaml $'value: v2\n' "change secret")"
  m2="$(write_commit "${repo}" secrets.sops.yaml $'value: v3\n' "change secret again")"
  tree="$(git -C "${repo}" rev-parse "${m1}^{tree}")"
  p_first="${m2}"
  p_second="${m1}"
  if [ "${parent_order}" = m1-m2 ]; then
    p_first="${m1}"
    p_second="${m2}"
  fi
  head="$(git -C "${repo}" -c user.name="Fixture Author" -c user.email="fixture@example.com" \
    commit-tree "${tree}" -p "${p_first}" -p "${p_second}" -m "replay merge")"
  set_head "${repo}" "${head}"
  write_pr "${data}" "${maintainer}" "${head}" 3
  write_files "${data}" "$(json_file secrets.sops.yaml '' modified)"
  write_commits "${data}" \
    "$(json_commit "${m1}" "${maintainer}" "${maintainer}" true "${base}")" \
    "$(json_commit "${m2}" "${maintainer}" "${maintainer}" true "${m1}")" \
    "$(json_commit "${head}" "${merge_author}" "${merge_committer}" "${merge_verified}" \
      "${p_first}" "${p_second}")"
}
make_replay_case maintainer-pr-replay-by-other-writer "${agent}" "${agent}" false
run_case "${repo}" "${data}" "${head}" reject maintainer-pr-replay-by-other-writer
make_replay_case maintainer-pr-replay-by-other-writer-reversed-parents "${agent}" "${agent}" false m1-m2
run_case "${repo}" "${data}" "${head}" reject maintainer-pr-replay-by-other-writer-reversed-parents
make_replay_case maintainer-pr-replay-by-maintainer-unverified "${maintainer}" "${maintainer}" false
run_case "${repo}" "${data}" "${head}" reject maintainer-pr-replay-by-maintainer-unverified

# 19. A maintainer's pull request with a verified encrypted change (M1 adds b.sops.yaml) plus an unverified
#     "Update branch" merge of main that brings main's encrypted blob in unchanged (the base tip's blob) passes:
#     the merge takes the base tip's blob, so it adds no encrypted content of its own.
new_case maintainer-pr-clean-merge-by-other-writer
base="$(write_commit "${repo}" secrets.sops.yaml $'value: v1\n' "base")"
base="$(write_commit "${repo}" app.yaml $'base\n' "base app")"
git -C "${repo}" checkout -q -b pr "${base}"
app_commit="$(write_commit "${repo}" app.yaml $'branch\n' "branch app")"
branch_commit="$(write_commit "${repo}" b.sops.yaml $'value: b1\n' "maintainer secret")"
git -C "${repo}" checkout -q main
main_commit="$(write_commit "${repo}" secrets.sops.yaml $'value: v2\n' "main secret")"
git -C "${repo}" checkout -q pr
git -C "${repo}" -c user.name="Fixture Author" -c user.email="fixture@example.com" merge -q --no-ff --no-edit main
head="$(git -C "${repo}" rev-parse HEAD)"
set_head "${repo}" "${head}"
write_pr "${data}" "${maintainer}" "${head}" 3
write_files "${data}" "$(json_file app.yaml '' modified)" "$(json_file b.sops.yaml '' added)" \
  "$(json_file secrets.sops.yaml '' modified)"
write_commits "${data}" \
  "$(json_commit "${app_commit}" "${agent}" "${agent}" false "${base}")" \
  "$(json_commit "${branch_commit}" "${maintainer}" "${maintainer}" true "${app_commit}")" \
  "$(json_commit "${head}" "${agent}" "${agent}" false "${branch_commit}" "${main_commit}")"
run_case "${repo}" "${data}" "${head}" accept maintainer-pr-clean-merge-by-other-writer

# 20. A maintainer's pull request whose old "Update branch" merge of main (U1) took main's encrypted blob at v2
#     while main was at v2, and main then moved to v3: U1's provider is main_v2, an ancestor of the base tip
#     (main at v3), and U1's other parent still holds the merge base's blob (v1), so U1 is a forward merge of
#     the base and clean, even after a later maintainer-verified merge U2 of main at v3. Like any PR that touches
#     b.sops.yaml, it passes.
new_case maintainer-pr-old-update-branch-after-main-moves
base="$(write_commit "${repo}" secrets.sops.yaml $'value: v1\n' "main v1")"
base="$(write_commit "${repo}" app.yaml $'base\n' "base app")"
git -C "${repo}" checkout -q -b pr "${base}"
app_commit="$(write_commit "${repo}" app.yaml $'branch\n' "branch app")"
m1="$(write_commit "${repo}" b.sops.yaml $'value: b1\n' "maintainer secret")"
git -C "${repo}" checkout -q main
main_v2="$(write_commit "${repo}" secrets.sops.yaml $'value: v2\n' "main v2")"
git -C "${repo}" checkout -q pr
git -C "${repo}" -c user.name="Fixture Author" -c user.email="fixture@example.com" merge -q --no-ff --no-edit main
u1="$(git -C "${repo}" rev-parse HEAD)"
git -C "${repo}" checkout -q main
main_v3="$(write_commit "${repo}" secrets.sops.yaml $'value: v3\n' "main v3")"
git -C "${repo}" checkout -q pr
git -C "${repo}" -c user.name="Fixture Author" -c user.email="fixture@example.com" merge -q --no-ff --no-edit main
head="$(git -C "${repo}" rev-parse HEAD)"
set_head "${repo}" "${head}"
write_pr "${data}" "${maintainer}" "${head}" 4
write_files "${data}" "$(json_file app.yaml '' modified)" "$(json_file b.sops.yaml '' added)" \
  "$(json_file secrets.sops.yaml '' modified)"
write_commits "${data}" \
  "$(json_commit "${app_commit}" "${agent}" "${agent}" false "${base}")" \
  "$(json_commit "${m1}" "${maintainer}" "${maintainer}" true "${app_commit}")" \
  "$(json_commit "${u1}" "${agent}" "${agent}" false "${m1}" "${main_v2}")" \
  "$(json_commit "${head}" "${maintainer}" "${maintainer}" true "${u1}" "${main_v3}")"
run_case "${repo}" "${data}" "${head}" accept maintainer-pr-old-update-branch-after-main-moves

# 21. The same old "Update branch" merge U1 (head still holds main's v2) with no later merge, while main moved on
#     to v3 (the base tip). Its head blob v2 equals the merge base's blob (main_v2, the merge base of head and base
#     tip), so the net diff does not name secrets.sops.yaml, and U1 is a clean forward merge of the base. Merging
#     this pull request cannot roll main back: head changed nothing in secrets.sops.yaml against its merge base
#     main_v2, while main_v3 did, so a merge into main keeps main_v3's v3. The pull request touches b.sops.yaml
#     and passes.
new_case maintainer-pr-old-update-branch-without-second-merge
base="$(write_commit "${repo}" secrets.sops.yaml $'value: v1\n' "main v1")"
base="$(write_commit "${repo}" app.yaml $'base\n' "base app")"
git -C "${repo}" checkout -q -b pr "${base}"
app_commit="$(write_commit "${repo}" app.yaml $'branch\n' "branch app")"
m1="$(write_commit "${repo}" b.sops.yaml $'value: b1\n' "maintainer secret")"
git -C "${repo}" checkout -q main
main_v2="$(write_commit "${repo}" secrets.sops.yaml $'value: v2\n' "main v2")"
git -C "${repo}" checkout -q pr
git -C "${repo}" -c user.name="Fixture Author" -c user.email="fixture@example.com" merge -q --no-ff --no-edit main
head="$(git -C "${repo}" rev-parse HEAD)"
git -C "${repo}" checkout -q main
write_commit "${repo}" secrets.sops.yaml $'value: v3\n' "main v3" >/dev/null
set_head "${repo}" "${head}"
write_pr "${data}" "${maintainer}" "${head}" 3
write_files "${data}" "$(json_file app.yaml '' modified)" "$(json_file b.sops.yaml '' added)"
write_commits "${data}" \
  "$(json_commit "${app_commit}" "${agent}" "${agent}" false "${base}")" \
  "$(json_commit "${m1}" "${maintainer}" "${maintainer}" true "${app_commit}")" \
  "$(json_commit "${head}" "${agent}" "${agent}" false "${m1}" "${main_v2}")"
run_case "${repo}" "${data}" "${head}" accept maintainer-pr-old-update-branch-without-second-merge

# 22. A re-run after main moved: a branch merged into the pull request has since landed on main, so the old
#     run's base tip does not contain the merge's provider commit and the API's commit list no longer lists
#     it. The merge is not clean (the identity check applies) instead of failing the provider-in-commit-list
#     check. With the merge signed and made by the maintainer, it passes and the changing commit is printed.
new_case rerun-after-main-moved-provider-landed-on-base
base="$(write_commit "${repo}" secrets.sops.yaml $'value: v1\n' "base")"
base="$(write_commit "${repo}" app.yaml $'base\n' "base app")"
git -C "${repo}" checkout -q -b landed "${base}"
landed_commit="$(write_commit "${repo}" secrets.sops.yaml $'value: v2\n' "landed secret")"
git -C "${repo}" checkout -q -b pr "${base}"
app_commit="$(write_commit "${repo}" app.yaml $'branch\n' "branch app")"
git -C "${repo}" -c user.name="Fixture Author" -c user.email="fixture@example.com" \
  merge -q --no-ff --no-edit landed
head="$(git -C "${repo}" rev-parse HEAD)"
set_head "${repo}" "${head}"
write_pr "${data}" "${maintainer}" "${head}" 2
write_files "${data}" "$(json_file app.yaml '' modified)" "$(json_file secrets.sops.yaml '' modified)"
write_commits "${data}" \
  "$(json_commit "${app_commit}" "${agent}" "${agent}" false "${base}")" \
  "$(json_commit "${head}" "${maintainer}" "${maintainer}" true "${app_commit}" "${landed_commit}")"
run_case "${repo}" "${data}" "${head}" accept rerun-after-main-moved-provider-landed-on-base
if [ "${last_rc}" -eq 0 ] && [[ "${last_out}" == *"${head}"* ]]; then
  record accepted-changing-commit-shas-printed 1
else
  record accepted-changing-commit-shas-printed 0 \
    "expected an accepted run naming ${head} (rc=${last_rc}): ${last_out}"
fi

# 22a. The same re-run after main moved, when the merge is not clean because landed's provider is not in the
#      base tip's history: a merge authored/committed by the agent fails, and so does the maintainer's
#      unverified merge; only the verified maintainer's own merge (case 22) passes.
make_rerun_after_main_moved_case() {
  local name="$1" merge_author="$2" merge_committer="$3" merge_verified="$4"
  local base app_commit landed_commit
  new_case "${name}"
  base="$(write_commit "${repo}" secrets.sops.yaml $'value: v1\n' "base")"
  base="$(write_commit "${repo}" app.yaml $'base\n' "base app")"
  git -C "${repo}" checkout -q -b landed "${base}"
  landed_commit="$(write_commit "${repo}" secrets.sops.yaml $'value: v2\n' "landed secret")"
  git -C "${repo}" checkout -q -b pr "${base}"
  app_commit="$(write_commit "${repo}" app.yaml $'branch\n' "branch app")"
  git -C "${repo}" -c user.name="Fixture Author" -c user.email="fixture@example.com" \
    merge -q --no-ff --no-edit landed
  head="$(git -C "${repo}" rev-parse HEAD)"
  set_head "${repo}" "${head}"
  write_pr "${data}" "${maintainer}" "${head}" 2
  write_files "${data}" "$(json_file app.yaml '' modified)" "$(json_file secrets.sops.yaml '' modified)"
  write_commits "${data}" \
    "$(json_commit "${app_commit}" "${agent}" "${agent}" false "${base}")" \
    "$(json_commit "${head}" "${merge_author}" "${merge_committer}" "${merge_verified}" \
      "${app_commit}" "${landed_commit}")"
}
make_rerun_after_main_moved_case rerun-after-main-moved-merge-by-agent "${agent}" "${agent}" false
run_case "${repo}" "${data}" "${head}" reject rerun-after-main-moved-merge-by-agent "${head}"
make_rerun_after_main_moved_case rerun-after-main-moved-merge-unverified "${maintainer}" "${maintainer}" false
run_case "${repo}" "${data}" "${head}" reject rerun-after-main-moved-merge-unverified "${head}"

printf 'sops-identity-test: %d passed, %d failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
