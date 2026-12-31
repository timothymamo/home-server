#!/usr/bin/env bash
# The guard of the molecule skip list (issue #133): ci-skip-decision.sh lets a pull request skip the molecule jobs
# when it changes only listed paths, which is safe only while nothing those jobs run reads a listed path. This
# check fails when one of the molecule jobs' inputs names a listed entry, so a new reader breaks make check (its
# scripts-test, in CI's always-on lint job) instead of hiding behind a skip.
#
# Usage: .github/scripts/ci-skip-readers.sh <root>
# <root> is the checkout to scan. The list itself (skip_folders and skip_files) comes from the ci-skip-decision.sh
# beside this script, never from <root>. The scan covers the molecule jobs' inputs under <root>: molecule/,
# .config/molecule/, roles/, playbooks/, inventories/example/, stacks/, bootstrap/ (but bootstrap/preseed.cfg, a
# listed file), requirements.yml, tools/, mk/ and Makefile (docs/design/testing.md, section "Which CI jobs a
# change needs"). It fails:
# - when a line that is not a comment (its first non-blank character is not #) names a listed entry: a folder
#   entry (dev/) or a file entry (.gitignore) counts at a path's start only, after the start of the line, a
#   character that cannot be part of a path, ./ or ../ (roles/dev/ is not dev/, roles/x/.gitignore is not
#   .gitignore), and a file entry only when no further path character follows it;
# - when a symlink among those inputs points into a listed folder or at a listed file.
# The allowlist below exempts mentions that are text, not reads: each a file and a fixed string, which is removed
# from that file's line before the line is checked again, so the rest of the line still counts.
# Prints each finding to stderr and exits 1; exits 2 on a usage error, a missing or unreadable list.
set -euo pipefail
export LC_ALL=C

# Text-only mentions: "<file>|<fixed string>", the file relative to <root>. Keep each narrow and give its reason.
allow=(
  # The scenario checks that bootstrap's output names the ansible-pull inventory; it reads nothing there.
  'molecule/bootstrap/verify.yml|(--inventory|-i)\\ninventories/home/hosts\.yml'
  # The scenario checks that the first step's reminder tells the maintainer to register the key in .sops.yaml.
  "molecule/bootstrap/verify.yml|'.sops.yaml' in"
  "molecule/bootstrap/verify.yml|.sops.yaml, then run --pull"
  # The scenario checks that the unit's ExecStart names the ansible-pull inventory; it reads nothing there.
  "molecule/pull/verify.yml|['\\\"]?inventories/home/hosts\\.yml"
  # The host's ansible-pull reads the home inventory from its own checkout; in molecule the unit is only written.
  'roles/pull/templates/pull-service.j2|--inventory inventories/home/hosts.yml'
  # bootstrap.sh's --pull step passes the home inventory to ansible-pull on the host; the scenario stubs it.
  'bootstrap/bootstrap.sh|--inventory inventories/home/hosts.yml'
  # bootstrap.sh's messages to the maintainer name a guide and .sops.yaml; they are printed, never read.
  'bootstrap/bootstrap.sh|next (docs/guides/bootstrap-a-host.md,'
  'bootstrap/bootstrap.sh|".sops.yaml, re-encrypt and merge'
  'bootstrap/bootstrap.sh|in .sops.yaml (a new host; docs/guides/bootstrap-a-host.md,'
  'bootstrap/bootstrap.sh|in .sops.yaml, re-encrypt and merge'
  'bootstrap/bootstrap.sh|in .sops.yaml first (docs/guides/bootstrap-a-host.md,'
  # Error messages that point to the design for the reason of a check; they are printed, never read.
  'roles/compose_stacks/tasks/main.yml|(docs/design/ownership.md)'
  'roles/compose_stacks/tasks/main.yml|(docs/design/compose-stacks.md#host-path-allowlist)'
  'molecule/compose_stacks/tasks/media_transcode.yml|docs/design/compose-stacks.md#host-path-allowlist'
  'molecule/compose_stacks/tasks/check_home_subnets.yml|(docs/design/security-model.md#exposure)'
  # Recipes and help texts of targets the molecule jobs never run (they run make test and make test-scenarios
  # only): make parses them, and runs none of them.
  'Makefile|dev/shellcheck.sh'
  'Makefile|dev/actionlint.sh'
  'Makefile|dev/gitleaks.sh'
  'Makefile|dev/secret-vars.sh'
  'Makefile|dev/host-requirements.sh'
  'Makefile|dev/host-wheels.sh'
  'Makefile|dev/check-home-values.sh'
  'Makefile|dev/worktree.sh'
  'Makefile|maintainer (CLAUDE.md, rule 11)'
  'Makefile|Enable .githooks,'
  'Makefile|core.hooksPath .githooks'
)

die() {
  printf 'ci-skip-readers: %s\n' "$1" >&2
  exit "${2:-2}"
}

[ "$#" -eq 1 ] || die "usage: ci-skip-readers.sh <root>"
[ -n "$1" ] && [ -d "$1" ] || die "not a folder: '$1'"
root="$(cd -- "$1" && pwd -P)" || die "cannot enter: '$1'"

decision="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/ci-skip-decision.sh"
[ -r "${decision}" ] || die "cannot read ${decision}"

# The entries of one array of ci-skip-decision.sh, one per line: read as text, never run.
read_list() {
  awk -v name="$1" '
    $0 == name "=(" { inside = 1; next }
    inside && $0 == ")" { inside = 0; done = 1; next }
    inside {
      sub(/^[[:space:]]+/, ""); sub(/[[:space:]]+$/, "")
      if ($0 != "" && $0 !~ /^#/) print
    }
    END { if (!done) exit 1 }
  ' "${decision}"
}

list="$(read_list skip_folders)" || die "no skip_folders list in ${decision}"
mapfile -t skip_folders <<< "${list}"
list="$(read_list skip_files)" || die "no skip_files list in ${decision}"
mapfile -t skip_files <<< "${list}"
[ -n "${skip_folders[0]-}" ] && [ -n "${skip_files[0]-}" ] || die "an empty skip list in ${decision}"

# Each entry as an extended regular expression that matches its mention at a path's start.
start='(^|[^A-Za-z0-9_./-]|\./)'
ere_escape() {
  printf '%s' "$1" | sed 's/[][\.*^$+?(){}|/]/\\&/g'
}
entries=()
patterns=()
for entry in "${skip_folders[@]}"; do
  [[ "${entry}" =~ ^[A-Za-z0-9_.][A-Za-z0-9_./-]*/$ ]] || die "not a folder entry: '${entry}'"
  entries+=("${entry}")
  patterns+=("${start}$(ere_escape "${entry}")")
done
for entry in "${skip_files[@]}"; do
  [[ "${entry}" =~ ^[A-Za-z0-9_.][A-Za-z0-9_./-]*[A-Za-z0-9_]$ ]] || die "not a file entry: '${entry}'"
  entries+=("${entry}")
  patterns+=("${start}$(ere_escape "${entry}")([^A-Za-z0-9_.-]|\$)")
done
any="$(IFS='|'; printf '%s' "${patterns[*]}")"

findings=0
finding() {
  printf 'ci-skip-readers: %s\n' "$1" >&2
  findings=$((findings + 1))
}

listed() {
  local path="$1" entry
  for entry in "${skip_folders[@]}"; do
    [[ "${path}/" == "${entry}"* ]] && return 0
  done
  for entry in "${skip_files[@]}"; do
    [[ "${path}" == "${entry}" ]] && return 0
  done
  return 1
}

check_line() {
  local file="$1" number="$2" line="$3" item i
  for item in "${allow[@]}"; do
    [[ "${item%%|*}" == "${file}" ]] || continue
    line="${line//"${item#*|}"/}"
  done
  for i in "${!entries[@]}"; do
    if [[ "${line}" =~ ${patterns[i]} ]]; then
      finding "${file}:${number}: names ${entries[i]}, on the molecule skip list (ci-skip-decision.sh)"
    fi
  done
}

check_file() {
  local file="$1" hit number line
  while IFS= read -r hit; do
    number="${hit%%:*}"
    line="${hit#*:}"
    [[ "${line}" =~ ^[[:space:]]*# ]] && continue
    check_line "${file}" "${number}" "${line}"
  done < <(grep -nIE -- "${any}" "${root}/${file}" || [ "$?" -eq 1 ])
}

check_link() {
  local file="$1" target resolved
  target="$(readlink -- "${root}/${file}")"
  [[ "${target}" == /* ]] || target="$(dirname -- "${root}/${file}")/${target}"
  resolved="$(realpath -s -m --relative-to="${root}" -- "${target}")"
  if listed "${resolved}"; then
    finding "${file}: a symlink to ${resolved}, on the molecule skip list (ci-skip-decision.sh)"
  fi
}

inputs=(molecule .config/molecule roles playbooks inventories/example stacks bootstrap requirements.yml tools mk
  Makefile)
while IFS= read -r -d '' path; do
  file="${path#"${root}/"}"
  [ "${file}" = bootstrap/preseed.cfg ] && continue
  if [ -L "${path}" ]; then
    check_link "${file}"
  else
    check_file "${file}"
  fi
done < <(
  for input in "${inputs[@]}"; do
    [ -e "${root}/${input}" ] || [ -L "${root}/${input}" ] || continue
    find "${root}/${input}" \( -type f -o -type l \) -print0
  done | sort -z
)

if [ "${findings}" -gt 0 ]; then
  printf 'ci-skip-readers: %d mention(s) of the molecule skip list in its inputs: remove the read, take the path off the list, or, for text that reads nothing, add it to the allowlist with its reason\n' "${findings}" >&2
  exit 1
fi
