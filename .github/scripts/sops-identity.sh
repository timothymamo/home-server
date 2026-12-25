#!/usr/bin/env bash
# The identity check of the secrets backend (prds/8-secrets-backend.md, CI acceptance criteria): a pull request
# that changes .sops.yaml or an encrypted file (*.sops.yaml, *.sops.yml, *.sops.json, anywhere) fails unless the
# maintainer made it. Run by .github/workflows/sops-identity.yml under pull_request_target, from the base branch's
# checkout, with the pull request's commits fetched as objects under refs/remotes/pull/head and never checked out.
#
# It trusts only what a pusher cannot forge, never a commit's author name or e-mail (whoever pushes sets them):
# - The pull request touches an encrypted file when its file list (the net diff against main) names one (as the
#   file or, for a rename, as the file it was renamed from: a rename and a deletion count), or when any of its
#   commits introduces encrypted content: a path whose blob differs from that path's blob in EVERY parent of the
#   commit (absent counts as a blob; a root commit introduces each of its paths, a commit of one parent each
#   path it changes). A merge that takes each encrypted file from one of its parents unchanged (a clean merge of
#   main, local or GitHub's "Update branch", whoever made it) introduces nothing. A pull request that touches
#   none passes.
# - Otherwise its author (the API's user.login) must be the maintainer, and every commit that introduces
#   encrypted content must be signed with verification.verified true and resolve, by the API's author.login, to
#   the maintainer's account, its committer too. A commit GitHub made (committer web-flow: a conflict resolved
#   on GitHub, the web editor, the contents API) that introduces encrypted content fails, whoever its author:
#   for web-flow, author.login is only the account GitHub maps the commit's author e-mail to, which a pusher
#   sets, so it is advisory and never lets such a commit through.
# - A merge that brings in an older version of an encrypted file (a rollback) introduces nothing, but the net
#   diff names the file: that gate is what stops it, by the pull request's author.
# - The API lists at most 250 commits of a pull request, and 3000 files: a pull request past either fails
#   closed, never checked in part. So does anything the check cannot read or that does not add up (a head that
#   moved while it ran, a commit count the list does not match): the new push's own run reports.
#
# No file name from the pull request is printed (a name could hold a workflow command); commits are named by
# their SHA and accounts by their login, each checked first.
#
# Environment: GH_TOKEN (the job's token: contents read, pull-requests read), REPO (owner/name), PR_NUMBER,
# HEAD_SHA (the event's head commit). Needs bash 4 or later, gh and git, as the runner has.
set -euo pipefail
export LC_ALL=C GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

# The maintainer's GitHub account: the one account allowed to change an encrypted file (CLAUDE.md, Project rules).
readonly maintainer="timothymamo"
# The account GitHub signs its own commits with.
readonly web_flow="web-flow"
readonly max_commits=250
readonly max_files=3000
# An encrypted file or sops's configuration, at any depth: .sops.yaml matches too, its name being empty before
# the suffix.
readonly encrypted_re='(^|/)[^/]*\.sops\.(yaml|yml|json)$'
# The same, written inside a jq string literal, where a backslash is doubled.
readonly encrypted_jq='(^|/)[^/]*\\.sops\\.(yaml|yml|json)$'

fail() {
  echo >&2 "sops-identity: $*: the check fails"
  exit 1
}

git_() { git --no-replace-objects "$@"; }

[[ "${REPO:-}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || fail "REPO is not owner/name"
[[ "${PR_NUMBER:-}" =~ ^[1-9][0-9]*$ ]] || fail "PR_NUMBER is not a number"
[[ "${HEAD_SHA:-}" =~ ^[0-9a-f]{40}$ ]] || fail "HEAD_SHA is not a full commit SHA"

# A login as printed: an account name, or a placeholder for anything else.
shown_login() {
  if [[ "$1" =~ ^[A-Za-z0-9-]+(\[bot\])?$ ]]; then
    printf '%s' "$1"
  else
    printf '(an account with an unexpected name)'
  fi
}

# --- The pull request itself, from the API: its author, its head and its commit count. ---
pr="$(gh api "repos/${REPO}/pulls/${PR_NUMBER}" \
  --jq '[.user.login // "", .head.sha // "", (.commits // -1 | tostring)] | join("|")')" ||
  fail "cannot read the pull request"
# | separates the fields: no login, SHA or number holds one, and unlike a tab it keeps an empty field in place.
IFS='|' read -r pr_author pr_head pr_commits <<<"${pr}"
[ "${pr_head}" = "${HEAD_SHA}" ] ||
  fail "the pull request's head is no longer ${HEAD_SHA}: the run of its new head checks it"
[[ "${pr_commits}" =~ ^[0-9]+$ ]] || fail "the API gave no commit count"
if [ "${pr_commits}" -gt "${max_commits}" ]; then
  fail "the pull request has ${pr_commits} commits, more than the ${max_commits} the API lists; it is not checked in part"
fi

fetched="$(git_ rev-parse --verify --quiet 'refs/remotes/pull/head^{commit}')" ||
  fail "the pull request's commits were not fetched"
[ "${fetched}" = "${HEAD_SHA}" ] || fail "the fetched head is not ${HEAD_SHA}: the run of its new head checks it"

# --- Its files: one line per file, 1 when it (or the name it was renamed from) is an encrypted file. ---
file_flags="$(gh api --paginate "repos/${REPO}/pulls/${PR_NUMBER}/files?per_page=100" \
  --jq ".[] | [.filename, (.previous_filename // \"\")] | map(select(test(\"${encrypted_jq}\"))) | length | tostring")" ||
  fail "cannot list the pull request's files"
file_count=0
touched=0
while IFS= read -r flag; do
  [ -n "${flag}" ] || continue
  file_count=$((file_count + 1))
  [ "${flag}" = 0 ] || touched=1
done <<<"${file_flags}"
if [ "${file_count}" -ge "${max_files}" ]; then
  fail "the pull request changes ${file_count} files or more, the most the API lists; it is not checked in part"
fi

# --- Its commits: SHA, author login, committer login, verified, parents. ---
commit_lines="$(gh api --paginate "repos/${REPO}/pulls/${PR_NUMBER}/commits?per_page=100" \
  --jq '.[] | [.sha, (.author.login // ""), (.committer.login // ""),
               (.commit.verification.verified // false | tostring), ([.parents[].sha] | join(" "))]
         | join("|")')" ||
  fail "cannot list the pull request's commits"
shas=()
declare -A c_author c_committer c_verified c_parents
while IFS='|' read -r sha author committer verified parents; do
  [ -n "${sha}" ] || continue
  [[ "${sha}" =~ ^[0-9a-f]{40}$ ]] || fail "the API listed a commit that is not a full SHA"
  shas+=("${sha}")
  c_author[${sha}]="${author}"
  c_committer[${sha}]="${committer}"
  c_verified[${sha}]="${verified}"
  c_parents[${sha}]="${parents}"
done <<<"${commit_lines}"
[ "${#shas[@]}" -eq "${pr_commits}" ] ||
  fail "the API listed ${#shas[@]} commits for a pull request of ${pr_commits}; it is not checked in part"
[ -n "${c_author[${HEAD_SHA}]+set}" ] || fail "the commit list does not hold the head ${HEAD_SHA}"

# Every git read runs in this shell and its failure ends the check: a read that failed in a subshell would leave
# an empty list, and an empty list passes. The diffs go through a file, since a shell variable drops NUL.
diff_file="$(mktemp)"

# Sets changed_paths to the encrypted files the commit changes against any of its parents (against nothing for a
# root commit), each once.
changed_paths=()
collect_changed() {
  local sha="$1" parent path
  local -A seen=()
  local -a parents bases
  changed_paths=()
  read -r -a parents <<<"${c_parents[${sha}]}"
  git_ cat-file -e "${sha}^{commit}" 2>/dev/null || fail "commit ${sha} was not fetched"
  for parent in "${parents[@]}"; do
    [[ "${parent}" =~ ^[0-9a-f]{40}$ ]] || fail "commit ${sha} has a parent that is not a full SHA"
    git_ cat-file -e "${parent}^{commit}" 2>/dev/null || fail "the parent ${parent} of ${sha} was not fetched"
  done
  if [ "${#parents[@]}" -eq 0 ]; then
    bases=(--root)
  else
    bases=("${parents[@]}")
  fi
  for parent in "${bases[@]}"; do
    if [ "${parent}" = "--root" ]; then
      git_ diff-tree -r --root --no-renames --name-only -z "${sha}" >"${diff_file}" ||
        fail "cannot read commit ${sha}"
    else
      git_ diff-tree -r --no-renames --name-only -z "${parent}" "${sha}" >"${diff_file}" ||
        fail "cannot diff commit ${sha} against ${parent}"
    fi
    while IFS= read -r -d '' path; do
      if [[ "${path}" =~ ${encrypted_re} ]] && [ -z "${seen[${path}]+set}" ]; then
        seen[${path}]=1
        changed_paths+=("${path}")
      fi
    done <"${diff_file}"
  done
}

# Sets blob to a path's blob in a commit, or to "absent" when the commit has no such path (the commit itself was
# checked to be there).
blob=''
blob_of() {
  blob="$(git_ rev-parse --verify --quiet "$1:$2" 2>/dev/null)" || blob='absent'
}

# Succeeds when the commit introduces encrypted content: one of its changed encrypted files (changed_paths, set
# for it) has a blob that differs from that file's blob in every parent. A root commit has no parent, so each
# of its paths does; a commit of one parent changed each path against it, so each does too.
introduces_content() {
  local sha="$1" path parent own
  local -a parents
  read -r -a parents <<<"${c_parents[${sha}]}"
  [ "${#changed_paths[@]}" -gt 0 ] || return 1
  [ "${#parents[@]}" -ge 2 ] || return 0
  for path in "${changed_paths[@]}"; do
    blob_of "${sha}" "${path}"
    own="${blob}"
    for parent in "${parents[@]}"; do
      blob_of "${parent}" "${path}"
      [ "${blob}" != "${own}" ] || continue 2
    done
    return 0
  done
  return 1
}

touching=()
for sha in "${shas[@]}"; do
  collect_changed "${sha}"
  if introduces_content "${sha}"; then
    touching+=("${sha}")
    touched=1
  fi
done

if [ "${touched}" -eq 0 ]; then
  echo "sops-identity: the pull request touches no encrypted file and no .sops.yaml: nothing to check"
  exit 0
fi

problems=0
problem() {
  echo >&2 "sops-identity: $*"
  problems=1
}

if [ "${pr_author}" != "${maintainer}" ]; then
  problem "the pull request touches an encrypted file or .sops.yaml, and it was opened by" \
    "$(shown_login "${pr_author}"), not the maintainer (${maintainer})"
fi

for sha in "${touching[@]}"; do
  author="${c_author[${sha}]}"
  committer="${c_committer[${sha}]}"
  if [ "${c_verified[${sha}]}" != "true" ]; then
    problem "commit ${sha} adds encrypted content and its signature is not verified by GitHub:" \
      "sign it (git commit -S) with a key registered on ${maintainer}'s account"
  fi
  if [ "${author}" != "${maintainer}" ]; then
    problem "commit ${sha} adds encrypted content and its author resolves to" \
      "$(shown_login "${author:-(no account)}"), not ${maintainer}"
  fi
  if [ "${committer}" = "${web_flow}" ]; then
    problem "commit ${sha} was made on GitHub (web-flow) and adds encrypted content of its own (a conflict" \
      "resolved on GitHub, or an edit there): make that commit locally and sign it"
  elif [ "${committer}" != "${maintainer}" ]; then
    problem "commit ${sha} adds encrypted content and its committer resolves to" \
      "$(shown_login "${committer:-(no account)}"), not ${maintainer}"
  fi
done

if [ "${problems}" -ne 0 ]; then
  fail "only the maintainer changes encrypted files, in signed commits of their own (CLAUDE.md, Project rules)"
fi
echo "sops-identity: the maintainer opened the pull request and made each of its ${#touching[@]} commit(s) that" \
  "introduce encrypted content"
