#!/usr/bin/env bash
# Decides whether a pull request's CI run may skip the molecule jobs (issue #65): it may when every path the pull
# request changes is on the allowlist below, paths no molecule scenario reads. The allowlist is never a denylist:
# a new or unknown path or an empty change runs every scenario, and an error prints nothing and exits non-zero,
# which fails the decision job and with it make check: it fails closed, never a skip.
#
# Usage: .github/scripts/ci-skip-decision.sh <base> <head>
# Run in the repository, with both revisions fetched. The changed paths are those of
# git diff --name-only --no-renames <base>...<head> (three dots: from the merge base, so the base branch's own
# commits after the fork do not count; no renames: a rename is its deletion and its addition, both checked).
# Prints exactly one line, skip or run, and exits 0; on an error, prints nothing to stdout and exits non-zero.
#
# Who reads each entry (none is read by a molecule scenario, molecule/, .config/molecule/, roles/, playbooks/,
# inventories/example/, mk/lang.mk's test, or anything else the molecule jobs run): docs/design/testing.md,
# section "Which CI jobs a change needs" (its tables "Area, readers and jobs" and "(a) More paths for the
# molecule skip list", which also name what stays off the list); the first entries' reasons are in the pull
# request of #65. A path joins only after that section shows it has no such reader. ci-skip-readers.sh, beside
# this script, keeps it so: it reads skip_folders, skip_files, skip_suffix and skip_suffix_folder from here and
# fails make check (scripts-test) when a molecule input names a listed path; keep each array assigned once, one
# entry per line, and each suffix value assigned once, or it fails closed.
set -euo pipefail
export LC_ALL=C

# Folders: every path under them.
skip_folders=(
  docs/
  prds/
  .claude/
  .pi/
  .github/ISSUE_TEMPLATE/
  inventories/home/host_vars/
  dev/
  .githooks/
)

# Files: these exact paths from the repository root.
skip_files=(
  .sops.yaml
  README.md
  SECURITY.md
  LICENSE
  NOTICE
  CLAUDE.md
  .dot-agent-deck.toml
  .gitleaksignore
  .github/pull_request_template.md
  .github/CODEOWNERS
  .github/co-author-addresses.txt
  .github/renovate.json5
  inventories/home/hosts.yml
  .yamllint
  .ansible-lint
  .gitignore
  bootstrap/preseed.cfg
)

# And a file named *.sops.yaml only at the repository root or anywhere under inventories/home/ (not only
# host_vars/, which the folder entry above already covers): SOPS-encrypted values of the host, which only the
# host's ansible.cfg decrypts (community.sops's vars plugin, the home inventory); molecule writes an Ansible
# configuration of its own and never reads inventories/home/. The same name anywhere else (a role,
# inventories/example/, playbooks/, molecule/, a fixture) may be read by a scenario: it runs.
skip_suffix=.sops.yaml
skip_suffix_folder=inventories/home/

die() {
  printf 'ci-skip-decision: %s\n' "$1" >&2
  exit "${2:-1}"
}

if [ "$#" -ne 2 ]; then
  die "usage: ci-skip-decision.sh <base> <head>" 2
fi
base="$1"
head="$2"

for rev in "${base}" "${head}"; do
  case "${rev}" in
    '' | -*) die "not a revision: '${rev}'" 2 ;;
  esac
  git rev-parse --verify --quiet "${rev}^{commit}" > /dev/null || die "unknown revision: '${rev}'"
done

skippable() {
  local path="$1" entry
  for entry in "${skip_folders[@]}"; do
    [[ "${path}" == "${entry}"* ]] && return 0
  done
  for entry in "${skip_files[@]}"; do
    [[ "${path}" == "${entry}" ]] && return 0
  done
  [[ "${path}" == *"${skip_suffix}" ]] || return 1
  [[ "${path}" != */* || "${path}" == "${skip_suffix_folder}"* ]]
}

# NUL-separated, so a name with a newline or a space is one path; the file names are only ever compared.
mapfile -d '' -t paths < <(git diff --name-only --no-renames -z "${base}...${head}" --)
wait "$!" || die "git diff ${base}...${head} failed"

if [ "${#paths[@]}" -eq 0 ]; then
  echo run
  exit 0
fi
for path in "${paths[@]}"; do
  if ! skippable "${path}"; then
    echo run
    exit 0
  fi
done
echo skip
