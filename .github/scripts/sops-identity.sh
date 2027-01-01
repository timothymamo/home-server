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
# - GitHub's file list compares the head with one common ancestor only, so the check also computes the net diff
#   itself, from git: an encrypted path counts when the head's blob differs from the base tip's (the base
#   branch's checkout, BASE_REF) and from that path's blob in at least one result of git merge-base --all. A
#   criss-cross history, where the base tip and the head both merge two of the base's ancestors, cannot hide a
#   rollback behind the one ancestor GitHub picks.
# - Otherwise its author (the API's user.login) must be the maintainer, and every commit that introduces
#   encrypted content must be signed with verification.verified true and resolve, by the API's author.login, to
#   the maintainer's account, its committer too. A commit GitHub made (committer web-flow: a conflict resolved
#   on GitHub, the web editor, the contents API) that introduces encrypted content fails, whoever its author:
#   for web-flow, author.login is only the account GitHub maps the commit's author e-mail to, which a pusher
#   sets, so it is advisory and never lets such a commit through.
# - A merge that brings in an older version of an encrypted file (a rollback, or the replay of a value a later
#   commit superseded) introduces nothing, so the commits that introduce content are not enough: on a pull
#   request that touches an encrypted file, every commit that changes an encrypted path must be the
#   maintainer's (author and committer, never web-flow) and verified, except a clean merge, whoever made it:
#   each encrypted file it changes either has the base tip's blob, or comes unchanged from one of its two
#   parents while the other holds every merge base's blob of the file (left it unchanged). The parent taken is
#   either in the base's history (a forward merge of the base, such as an "Update branch" that main has since
#   moved past) or one of the pull request's listed commits (its own side, checked in turn; a parent that is
#   neither, such as a branch merged in that has since landed on main when an old run is re-run, makes the
#   merge not clean, so it must be the maintainer's own). A replay or a rollback is not clean: the side that
#   holds the later version changed the file too, so neither side was taken unchanged. The pull request's
#   author alone does not let such a commit through: on the maintainer's own pull request another writer could
#   push it.
#   Why a forward merge of the base brings no value to main: the version it takes is one main itself held, and
#   the side it merges into had not changed the file since their merge base, so the merge only moves that file
#   along main's history. The head's blob is then that version of main's, the base tip's or one the pull
#   request's own later commits set, and those commits are in touching or changing, checked like any other;
#   the net diff still counts the file whenever the head differs from the base tip and a merge base, which
#   requires the maintainer to have opened the pull request. Merging such a head into main (three-way, from
#   the version the two share) keeps main's own later version, so the stale one is never brought back.
#   What it costs: nothing for a merge of the base, old or new; a merge that changes a file both sides
#   changed (a conflict resolved, by hand or on GitHub, or a conflict-free blend) must be the maintainer's own
#   signed commit.
#   What remains: a verified commit of the maintainer's that changes an encrypted path counts as theirs
#   wherever it came from, so an old one merged in from outside main (another branch, a fork) still passes.
#   An accepted run prints the SHA of every commit it accepted, for the maintainer to compare with the commits
#   they pushed before merging (docs/guides/add-a-secret.md).
# - The API lists at most 250 commits of a pull request, and 3000 files: a pull request past either fails
#   closed, never checked in part. So does anything the check cannot read or that does not add up (a head that
#   moved while it ran, a commit count the list does not match): the new push's own run reports.
#
# No file name from the pull request is printed (a name could hold a workflow command); commits are named by
# their SHA and accounts by their login, each checked first.
#
# Environment: GH_TOKEN (the job's token: contents read, pull-requests read), REPO (owner/name), PR_NUMBER,
# HEAD_SHA (the event's head commit), BASE_REF (the base branch's name, default main; its local branch, which
# the checkout creates, is the base tip). Needs bash 4 or later, gh and git, as the runner has.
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
base_ref="${BASE_REF:-main}"
if ! [[ "${base_ref}" =~ ^[A-Za-z0-9._/-]+$ ]] || ! git check-ref-format --branch "${base_ref}" >/dev/null 2>&1; then
  fail "BASE_REF is not a branch name"
fi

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
base_tip="$(git_ rev-parse --verify --quiet "refs/heads/${base_ref}^{commit}")" ||
  fail "the base branch's tip is not checked out"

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
trap 'rm -f -- "${diff_file}"' EXIT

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

# Succeeds when the merge is clean for each of its changed encrypted files (changed_paths, set for it): the
# file has the base tip's blob, or (a merge of two parents) the merge took it unchanged from one parent while
# the other parent holds every merge base's blob of it (did not change it). The parent taken is either in the
# base's history (a forward merge of the base) or one of the pull request's listed commits (its own side,
# checked themselves). Such a merge cannot bring back a version a later commit superseded: the side that holds
# the later version changed the file too, so neither side is taken unchanged. An older version of main's
# merged over the pull request's newer one (a rollback) is not clean for the same reason.
is_clean_merge() {
  local sha="$1" path own tip mb mb_blob p1_blob p2_blob provider rc
  local -a parents bases
  read -r -a parents <<<"${c_parents[${sha}]}"
  [ "${#parents[@]}" -ge 2 ] || return 1
  bases=()
  if [ "${#parents[@]}" -eq 2 ]; then
    rc=0
    git_ merge-base --all "${parents[0]}" "${parents[1]}" >"${diff_file}" || rc=$?
    if [ "${rc}" -gt 1 ] || { [ "${rc}" -eq 1 ] && [ -s "${diff_file}" ]; }; then
      fail "cannot compute the merge bases of the parents of ${sha}"
    fi
    while IFS= read -r mb; do
      [[ "${mb}" =~ ^[0-9a-f]{40}$ ]] || fail "git merge-base gave a line that is not a full SHA"
      bases+=("${mb}")
    done <"${diff_file}"
  fi
  for path in "${changed_paths[@]}"; do
    blob_of "${sha}" "${path}"
    own="${blob}"
    blob_of "${base_tip}" "${path}"
    tip="${blob}"
    [ "${own}" != "${tip}" ] || continue
    [ "${#bases[@]}" -gt 0 ] || return 1
    blob_of "${parents[0]}" "${path}"
    p1_blob="${blob}"
    blob_of "${parents[1]}" "${path}"
    p2_blob="${blob}"
    if [ "${own}" = "${p1_blob}" ]; then
      provider="${parents[0]}"
    elif [ "${own}" = "${p2_blob}" ]; then
      provider="${parents[1]}"
    else
      return 1
    fi
    for mb in "${bases[@]}"; do
      blob_of "${mb}" "${path}"
      mb_blob="${blob}"
      # The parent that was not taken must hold the merge base's blob: it did not change the file.
      if [ "${provider}" = "${parents[0]}" ]; then
        [ "${p2_blob}" = "${mb_blob}" ] || return 1
      else
        [ "${p1_blob}" = "${mb_blob}" ] || return 1
      fi
    done
    rc=0
    git_ merge-base --is-ancestor "${provider}" "${base_tip}" || rc=$?
    [ "${rc}" -le 1 ] || fail "cannot tell whether ${provider} is in the base's history"
    # rc 0: a forward merge of the base (the provider is in its history, the other side left the file as every
    # merge base had it): clean. rc 1: the provider is on the pull request's side, so it must be one of the
    # pull request's listed commits, each checked in turn. A provider that is neither makes the merge not
    # clean, so the merge itself must be the maintainer's verified commit: a re-run of an old run, whose base
    # tip predates a branch that was merged into the pull request and has since landed on main (and so left
    # the commit list), then still passes on the maintainer's merge (issue #59, item 9).
    if [ "${rc}" -eq 1 ] && [ -z "${c_author[${provider}]+set}" ]; then
      return 1
    fi
  done
  return 0
}

# touching: the commits that introduce encrypted content. changing: the other commits that change an encrypted
# path and are not clean merges (the base tip's version, a forward merge of the base, or one side's version
# taken unchanged from the pull request's own side).
touching=()
changing=()
for sha in "${shas[@]}"; do
  collect_changed "${sha}"
  [ "${#changed_paths[@]}" -gt 0 ] || continue
  if introduces_content "${sha}"; then
    touching+=("${sha}")
    touched=1
  elif ! is_clean_merge "${sha}"; then
    changing+=("${sha}")
  fi
done

# --- The net diff, from git: each encrypted path whose head blob differs from the base tip's and from at least
# one merge base's (any, when the histories share none). ---
# git merge-base exits 1, printing nothing, when the histories share no commit, and above 1 on an error.
merge_base_rc=0
git_ merge-base --all "${HEAD_SHA}" "${base_tip}" >"${diff_file}" || merge_base_rc=$?
if [ "${merge_base_rc}" -gt 1 ] || { [ "${merge_base_rc}" -eq 1 ] && [ -s "${diff_file}" ]; }; then
  fail "cannot compute the merge bases of the head and the base tip"
fi
merge_bases=()
while IFS= read -r line; do
  [[ "${line}" =~ ^[0-9a-f]{40}$ ]] || fail "git merge-base gave a line that is not a full SHA"
  merge_bases+=("${line}")
done <"${diff_file}"
declare -A off_base=() off_merge_base=()
git_ diff-tree -r --no-renames --name-only -z "${base_tip}" "${HEAD_SHA}" >"${diff_file}" ||
  fail "cannot diff the head against the base tip"
while IFS= read -r -d '' path; do
  if [[ "${path}" =~ ${encrypted_re} ]]; then off_base[${path}]=1; fi
done <"${diff_file}"
for merge_base in "${merge_bases[@]}"; do
  git_ diff-tree -r --no-renames --name-only -z "${merge_base}" "${HEAD_SHA}" >"${diff_file}" ||
    fail "cannot diff the head against the merge base ${merge_base}"
  while IFS= read -r -d '' path; do
    if [[ "${path}" =~ ${encrypted_re} ]]; then off_merge_base[${path}]=1; fi
  done <"${diff_file}"
done
# The net diff names an encrypted file: the pull request touches one, even when no commit introduces content
# (a rollback).
for path in "${!off_base[@]}"; do
  [ "${#merge_bases[@]}" -eq 0 ] || [ -n "${off_merge_base[${path}]+set}" ] || continue
  touched=1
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

for sha in "${changing[@]}"; do
  author="${c_author[${sha}]}"
  committer="${c_committer[${sha}]}"
  if [ "${c_verified[${sha}]}" != "true" ]; then
    problem "commit ${sha} changes an encrypted file and is not a clean merge (the base tip's version, a" \
      "forward merge of the base, or one side's version unchanged) and has no signature GitHub verifies:" \
      "sign it with a key registered on ${maintainer}'s account"
  fi
  if [ "${author}" != "${maintainer}" ] || [ "${committer}" != "${maintainer}" ]; then
    problem "commit ${sha} changes an encrypted file and is not a clean merge (the base tip's version, a" \
      "forward merge of the base, or one side's version unchanged)" \
      "and was not made by ${maintainer} (author $(shown_login "${author:-(no account)}")," \
      "committer $(shown_login "${committer:-(no account)}"))"
  fi
done

if [ "${problems}" -ne 0 ]; then
  fail "only the maintainer changes encrypted files, in signed commits of their own (CLAUDE.md, Project rules)"
fi
echo "sops-identity: the maintainer opened the pull request and made each of its ${#touching[@]} commit(s) that" \
  "introduce encrypted content and its ${#changing[@]} other commit(s) that bring an encrypted file's version in"
# The accepted commits by SHA, for the maintainer to compare with the commits they pushed before merging: a
# verified commit of theirs from outside main passes too (docs/guides/add-a-secret.md).
for sha in "${touching[@]+"${touching[@]}"}"; do
  echo "sops-identity: accepted, introduces encrypted content: ${sha}"
done
for sha in "${changing[@]+"${changing[@]}"}"; do
  echo "sops-identity: accepted, brings an encrypted file's version in: ${sha}"
done
