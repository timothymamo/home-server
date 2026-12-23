#!/usr/bin/env bash
# The co-author trailer check (docs/adr/0005-...): every Co-Authored-By trailer, author address and committer
# address of the commits in <base>..<head> must be one .github/co-author-addresses.txt lists, as the base
# commit holds it, since a squash merge credits every distinct author and GitHub credits the account an
# address belongs to with every commit whose trailer names it.
#
# - A trailer is a line whose trimmed form starts with Co-Authored-By in any letter case, then optional spaces
#   or tabs, then a colon. One with no @ names nobody's account and passes, such as
#   "Co-Authored-By: pi (DeepSeek V4.1 Flash)". Any other must end in exactly one <address>, with no @ or angle
#   bracket outside it, whose address the list holds, compared in any letter case.
# - An empty author or committer address passes: git accepts an empty user.email, which credits no account.
# - It fails closed: a range that is not a plain two-dot range of two revisions, a base it cannot resolve, a
#   list it cannot read at the base or that holds a line that is not one address or an address twice, and a
#   range that holds no commit all fail the check.
# - Every git call reads with --no-replace-objects and without the global and system git configuration, so no
#   replace ref or configuration outside the repository changes the commits, the list or the messages. The
#   repository's own .git/config is not isolated.
#
# Usage: .github/scripts/coauthor-trailers.sh <base>..<head>   (from the repository root)
# Needs bash 4 or later (associative arrays), as CI's runner and the VM have; not macOS's /bin/bash 3.2.
set -euo pipefail

list_path=.github/co-author-addresses.txt
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

fail() {
  echo >&2 "coauthor-trailers: $*: the check fails closed"
  exit 1
}

git_() { git --no-replace-objects "$@"; }

[ "$#" -eq 1 ] || fail "usage: $0 <base>..<head>"
range=$1
case "${range}" in
*[[:space:]]*) fail "the range $(printf %q "${range}") holds white space" ;;
*...*) fail "the range $(printf %q "${range}") is a three-dot range; want a two-dot range a..b" ;;
esac
base=${range%%..*}
head=${range#*..}
if [ "${base}..${head}" != "${range}" ] || [[ "${head}" == *..* ]]; then
  fail "the range $(printf %q "${range}") is not exactly one two-dot range a..b"
fi
[ -n "${base}" ] && [ -n "${head}" ] || fail "both sides of the range $(printf %q "${range}") must name a revision"
[[ "${base}" != -* && "${head}" != -* ]] || fail "a revision never starts with a dash"

base_sha="$(git_ rev-parse --verify --quiet --end-of-options "${base}^{commit}")" ||
  fail "cannot resolve the base $(printf %q "${base}")"
git_ rev-parse --verify --quiet --end-of-options "${head}^{commit}" >/dev/null ||
  fail "cannot resolve the head $(printf %q "${head}")"

# The allow list, at the base commit: one address per line, lower-cased; blank lines and # comments skipped.
list="$(git_ show "${base_sha}:${list_path}")" || fail "cannot read ${list_path} at the base ${base_sha}"
declare -A allowed=()
num=0
while IFS= read -r line || [ -n "${line}" ]; do
  num=$((num + 1))
  line="${line#"${line%%[![:space:]]*}"}"
  line="${line%"${line##*[![:space:]]}"}"
  [ -z "${line}" ] || [[ "${line}" == '#'* ]] && continue
  at="${line//[^@]/}"
  if [[ "${line}" =~ [[:space:]\<\>] ]] || [ "${#at}" -ne 1 ]; then
    fail "${list_path} line ${num}: $(printf %q "${line}") is not one address (no white space or angle brackets, exactly one @)"
  fi
  addr="${line,,}"
  [ -z "${allowed[${addr}]:-}" ] || fail "${list_path} line ${num}: ${addr} is already listed on line ${allowed[${addr}]}"
  allowed[${addr}]=${num}
done <<<"${list}"

findings=0
finding() {
  echo "commit $1: $(printf %q "$2"): $3"
  findings=$((findings + 1))
}

# trailer_problem prints why a trailer's value, the text after its colon, is refused, or nothing.
trailer_problem() {
  local value="$1" name addr at
  [[ "${value}" == *@* ]] || return 0
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  if [[ "${value}" != *'<'* || "${value}" != *'>' ]]; then
    echo "the address is not written as one <address> at the end of the trailer"
    return 0
  fi
  name="${value%<*}"
  addr="${value##*<}"
  addr="${addr%>}"
  at="${addr//[^@]/}"
  if [[ "${name}" == *[@\<\>]* ]]; then
    echo "the trailer holds an @ or an angle bracket outside its one <address>"
  elif [[ "${addr}" =~ [\<\>[:blank:]] ]] || [ "${#at}" -ne 1 ]; then
    echo "<${addr}> is no well-formed address"
  elif [ -z "${allowed[${addr,,}]:-}" ]; then
    echo "${addr} is not an address of the project (${list_path}): GitHub credits that address's account"
  fi
}

# Each commit as four NUL-separated fields, its full SHA, author address, committer address and raw message,
# with -z's NUL after every commit; one more NUL closes the last record whether git wrote one or not.
commits=0
while IFS= read -r -d '' sha; do
  [ -n "${sha}" ] || continue
  [ "${sha}" != LOGFAILED ] || fail "git log ${range} failed"
  [[ "${sha}" =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]] || fail "git log printed $(printf %q "${sha}") where a full commit SHA belongs"
  IFS= read -r -d '' author || fail "git log's output ends inside commit ${sha}"
  IFS= read -r -d '' committer || fail "git log's output ends inside commit ${sha}"
  IFS= read -r -d '' message || fail "git log's output ends inside commit ${sha}"
  commits=$((commits + 1))
  for pair in "author ${author}" "committer ${committer}"; do
    role="${pair%% *}"
    addr="${pair#* }"
    if [ -n "${addr}" ] && [ -z "${allowed[${addr,,}]:-}" ]; then
      finding "${sha}" "${role} ${addr}" "the commit's ${role}, ${addr}, is not an address of the project (${list_path}): a squash merge credits that address's account"
    fi
  done
  while IFS= read -r line || [ -n "${line}" ]; do
    trailer="${line#"${line%%[![:space:]]*}"}"
    trailer="${trailer%"${trailer##*[![:space:]]}"}"
    lower="${trailer,,}"
    [[ "${lower}" =~ ^co-authored-by[[:blank:]]*: ]] || continue
    problem="$(trailer_problem "${trailer#*:}")"
    [ -z "${problem}" ] || finding "${sha}" "${trailer}" "${problem}"
  done <<<"${message}"
done < <(
  git_ log -z --no-color --no-show-signature --no-notes --format='%H%x00%ae%x00%ce%x00%B' --end-of-options "${range}" ||
    printf 'LOGFAILED\0'
  printf '\0'
)

[ "${commits}" -gt 0 ] || fail "the range ${range} holds no commit, or git log could not read it"
echo "coauthor-trailers: read ${commits} commit(s) of ${range}"
if [ "${findings}" -gt 0 ]; then
  echo >&2 "coauthor-trailers: ${findings} finding(s). Name the co-author without an address (Co-Authored-By: pi (DeepSeek V4.1 Flash)), or with one ${list_path} lists; see the Commits section of .claude/skills/ansible-tdd/SKILL.md."
  exit 1
fi
