#!/usr/bin/env bash
# The guard of the molecule skip list (issue #133): ci-skip-decision.sh lets a pull request skip the molecule jobs
# when it changes only listed paths, which is safe only while nothing those jobs run reads a listed path. This
# check fails when one of the molecule jobs' inputs names a listed path, so a new reader breaks make check (its
# scripts-test, in CI's always-on lint job) instead of hiding behind a skip.
#
# Usage: .github/scripts/ci-skip-readers.sh <root>
# <root> is the checkout to scan; it must hold Makefile and molecule/. The list itself (skip_folders, skip_files,
# skip_suffix and skip_suffix_folder) comes from the ci-skip-decision.sh beside this script, never from <root>,
# and must keep its shape: each array assigned once, one entry per line, each suffix value assigned once, and no
# other change to any of them. The scan covers the molecule jobs' inputs under <root>: molecule/,
# .config/molecule/, roles/, playbooks/, inventories/example/, stacks/, bootstrap/ (but bootstrap/preseed.cfg, a
# listed file), requirements.yml, tools/, mk/, Makefile, collections/ and .github/workflows/ci.yml
# (docs/design/testing.md, section "Which CI jobs a change needs"). Every file is read as text, binary ones too.
#
# A line that is not a comment (its first non-blank character is not #) names a listed path when, at a path's
# start (the start of the line, a character that cannot be part of a path, ./, ../, }/, )/ or $NAME/), it holds:
# - a folder entry, with or without its slash, then a character that cannot be part of a name or the line's end
#   (dev/x, dev/ and dev all name dev/; roles/dev/, /dev/null and devnull do not);
# - a file entry, then such a character or the line's end (.gitignore; not roles/x/.gitignore or .gitignore.d);
# - a proper parent of a listed path (inventories/home, inventories), with or without its slash and with nothing
#   after it but such a character, unless that parent is itself a scanned input (bootstrap);
# - a name ending in the skip suffix (.sops.yaml) at the root (x.sops.yaml) or under the suffix folder
#   (inventories/home/group_vars/x.sops.yaml); a role's roles/r/files/x.sops.yaml is not one.
# A symlink among the inputs is followed, hop by hop and to its end, and fails when any hop or its end is a listed
# path, under one, a parent of one (the root included) or a suffix file, and when it loops.
#
# The allowlist below exempts lines that are text, not reads: each item a file and one whole line of it, compared
# after trimming the line's leading and trailing blanks. A line in the recipe of make's test or test-scenarios
# target (Makefile, mk/*.mk), which the molecule jobs run, is never exempt.
# Prints each finding to stderr and exits 1. Fails closed: exits 2 on a usage error, a missing Makefile or
# molecule/, a missing, unreadable or reshaped list, a find or grep error, or an unreadable file.
set -euo pipefail
export LC_ALL=C

# Text-only lines: "<file>|<whole line, trimmed>", the file relative to <root>. Keep each narrow and give its reason.
# Each item is the line's literal text: a $ or a closing \ in it is meant as written (SC2016, SC1003).
# shellcheck disable=SC1003,SC2016
allow=(
  # The scenario checks that the first step's reminder tells the maintainer to register the key in .sops.yaml.
  "molecule/bootstrap/verify.yml|'.sops.yaml' in"
  "molecule/bootstrap/verify.yml|.sops.yaml, then run --pull), never the private key, and keep the key's content as it was seeded"
  # The unit's ExecStart names the ansible-pull inventory the host reads from its own checkout; in molecule the
  # unit is only written, and bootstrap.sh's --pull step, which passes the same inventory, is stubbed.
  'roles/pull/templates/pull-service.j2|--inventory inventories/home/hosts.yml --limit homeserver \'
  'bootstrap/bootstrap.sh|--inventory inventories/home/hosts.yml --limit homeserver \'
  # bootstrap.sh's messages to the maintainer name a guide and .sops.yaml; they are printed, never read.
  'bootstrap/bootstrap.sh|say "next (docs/guides/bootstrap-a-host.md, \"Back up and register a new age identity\"): store a copy of" \'
  'bootstrap/bootstrap.sh|".sops.yaml, re-encrypt and merge; then run: bash $0 --pull"'
  'bootstrap/bootstrap.sh|say "next: if this public key is not yet in .sops.yaml (a new host; docs/guides/bootstrap-a-host.md," \'
  'bootstrap/bootstrap.sh|"register the public key in .sops.yaml, re-encrypt and merge; then run: bash $0 --pull." \'
  'bootstrap/bootstrap.sh|"public key in .sops.yaml first (docs/guides/bootstrap-a-host.md," \'
  # Error messages that point to the design for the reason of a check; they are printed, never read.
  'roles/compose_stacks/tasks/main.yml|passed by playbooks/services.yml (docs/design/ownership.md); compose_stacks_service_name, when set, the'
  'roles/compose_stacks/tasks/main.yml|(docs/design/compose-stacks.md#host-path-allowlist), never under a sticky world-writable folder; found'
  'molecule/compose_stacks/tasks/media_transcode.yml|/var/cache/home-server as root:root 0755 (PRD #13, docs/design/compose-stacks.md#host-path-allowlist);'
  'molecule/compose_stacks/tasks/check_home_subnets.yml|HOME_SUBNETS must be a list of valid IPv4 or IPv6 CIDRs (docs/design/security-model.md#exposure);'
  # The mount option dev (a word of mount(8)), named in the role's messages and set by the scenario: no path.
  'roles/mounts/tasks/main.yml|file_mode, dir_mode, forceuid, forcegid, nosuid, nodev, suid, dev or _netdev, which the role writes or'
  'roles/mounts/tasks/main.yml|[uid, gid, file_mode, dir_mode, forceuid, forcegid, nosuid, nodev, suid, dev, _netdev, noperm, guest,'
  'molecule/mounts/converge.yml|- name: dev'
  'molecule/mounts/converge.yml|option: dev'
  'molecule/mounts/converge.yml|option_key: dev'
  # Jinja loop variables named dev (a service's device) and docs (YAML documents): no path.
  "molecule/compose_stacks/tasks/check_literal_paths.yml|{%- for dev in svc.get('devices', []) -%}"
  'molecule/compose_stacks/tasks/check_literal_paths.yml|{%- if dev is mapping -%}'
  'molecule/compose_stacks/tasks/check_literal_paths.yml|{%- elif dev is string -%}'
  "molecule/compose_stacks/tasks/home_automation_config.yml|{%- for dev in svc.get('devices', []) -%}"
  'molecule/compose_stacks/tasks/home_automation_config.yml|{%- if dev is mapping -%}'
  'molecule/compose_stacks/tasks/home_automation_config.yml|{%- elif dev is string -%}'
  'molecule/compose_stacks/tasks/home_automation_config.yml|{%- set dev = svc.devices[0] -%}'
  "molecule/compose_stacks/tasks/home_automation_raw_compose.yml|{%- for dev in (svc.get('devices', []) if svc is mapping else []) -%}"
  'molecule/compose_stacks/tasks/home_automation_raw_compose.yml|{%- if dev is mapping -%}'
  'molecule/compose_stacks/tasks/home_automation_raw_compose.yml|{%- elif dev is string -%}'
  'molecule/compose_stacks/tasks/home_automation_raw_compose.yml|{%- set dev = svc.devices[0] -%}'
  "molecule/compose_stacks/tasks/media_config.yml|{%- for dev in svc.get('devices', []) -%}"
  'molecule/compose_stacks/tasks/media_config.yml|{%- if dev is mapping -%}'
  'molecule/compose_stacks/tasks/media_config.yml|{%- elif dev is string -%}'
  "molecule/compose_stacks/tasks/media_raw_compose.yml|{%- for dev in svc.get('devices', []) -%}"
  'molecule/compose_stacks/tasks/media_raw_compose.yml|{%- if dev is mapping -%}'
  'molecule/compose_stacks/tasks/media_raw_compose.yml|{%- elif dev is string -%}'
  'molecule/compose_stacks/tasks/monitoring_raw_compose.yml|{%- set docs = [] -%}'
  'molecule/compose_stacks/tasks/monitoring_raw_compose.yml|{{ docs }}'
  # make lint's folders and help text: the lint job runs them, the molecule jobs never do (they run make test and
  # make test-scenarios only, whose recipes are never exempt).
  'mk/lang.mk|ANSIBLE_DIRS := roles playbooks collections inventories molecule'
  'mk/lang.mk|lint: ## yamllint and ansible-lint on roles/, playbooks/, collections/, inventories/ and molecule/'
  # Recipes and help texts of targets the molecule jobs never run: make parses them, and runs none of them.
  'Makefile|dev/shellcheck.sh || failed="$$failed shellcheck"; \'
  'Makefile|dev/actionlint.sh || failed="$$failed actionlint"; \'
  'Makefile|dev/gitleaks.sh || failed="$$failed gitleaks"; \'
  'Makefile|dev/secret-vars.sh || failed="$$failed secret-vars"; \'
  'Makefile|@dev/host-requirements.sh'
  'Makefile|@dev/host-requirements.sh --check'
  'Makefile|@dev/host-wheels.sh'
  'Makefile|@command -v jq >/dev/null || { echo "scripts-test: jq is not installed: report it to the maintainer (CLAUDE.md, rule 11)" >&2; exit 1; }; \'
  'Makefile|@dev/check-home-values.sh'
  'Makefile|@dev/worktree.sh "$(BRANCH)"'
  # make git-hooks, the maintainer's one-time setting of the hooks folder; no molecule job runs it.
  'Makefile|git-hooks: ## Enable .githooks, which refuse commits and pushes to main'
  'Makefile|git config core.hooksPath .githooks'
)

die() {
  printf 'ci-skip-readers: %s\n' "$1" >&2
  exit "${2:-2}"
}

[ "$#" -eq 1 ] || die "usage: ci-skip-readers.sh <root>"
[ -n "$1" ] && [ -d "$1" ] || die "not a folder: '$1'"
root="$(cd -- "$1" && pwd -P)" || die "cannot enter: '$1'"
[ -f "${root}/Makefile" ] || die "no Makefile in ${root}: not a checkout of this repository"
[ -d "${root}/molecule" ] || die "no molecule/ in ${root}: not a checkout of this repository"

decision="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/ci-skip-decision.sh"
[ -r "${decision}" ] || die "cannot read ${decision}"

# One list of ci-skip-decision.sh, read as text, never run: an array's entries one per line, or a scalar's value.
# Fails when the name is assigned anywhere but on its one definition line (name=( alone, or name=value), so a
# second assignment, a += or a one-line array is an error; a ${name...} expansion is no assignment.
read_list() {
  awk -v name="$1" -v kind="$2" '
    function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }
    {
      line = trim($0)
      if (inside) {
        if (line == ")") { inside = 0; closed = 1; next }
        if (line != "" && line !~ /^#/) print line
        next
      }
      if (line ~ /^#/) next
      rest = line
      while (match(rest, "[$][{][#!]?" name "([^A-Za-z0-9_]|$)")) rest = substr(rest, 1, RSTART - 1) substr(rest, RSTART + RLENGTH)
      if (rest !~ ("(^|[^A-Za-z0-9_])" name "([^A-Za-z0-9_]|$)")) next
      count++
      if (kind == "array" && line == name "=(") { inside = 1; next }
      if (kind == "scalar" && line ~ ("^" name "=[A-Za-z0-9_./-]+$")) { print substr(line, length(name) + 2); closed = 1; next }
      bad = 1
    }
    END { if (bad || count != 1 || !closed || inside) exit 1 }
  ' "${decision}"
}

list="$(read_list skip_folders array)" || die "skip_folders in ${decision} is not one array, one entry per line"
mapfile -t skip_folders <<< "${list}"
list="$(read_list skip_files array)" || die "skip_files in ${decision} is not one array, one entry per line"
mapfile -t skip_files <<< "${list}"
[ -n "${skip_folders[0]-}" ] && [ -n "${skip_files[0]-}" ] || die "an empty skip list in ${decision}"
skip_suffix="$(read_list skip_suffix scalar)" || die "skip_suffix in ${decision} is not one plain assignment"
skip_suffix_folder="$(read_list skip_suffix_folder scalar)" ||
  die "skip_suffix_folder in ${decision} is not one plain assignment"
[[ "${skip_suffix}" =~ ^\.[A-Za-z0-9_.-]+$ ]] || die "not a suffix: '${skip_suffix}'"
[[ "${skip_suffix_folder}" =~ ^[A-Za-z0-9_.][A-Za-z0-9_./-]*/$ ]] || die "not a folder: '${skip_suffix_folder}'"

inputs=(molecule .config/molecule roles playbooks inventories/example stacks bootstrap requirements.yml tools mk
  Makefile collections .github/workflows/ci.yml)

# Each listed path as an extended regular expression that matches its mention at a path's start.
start='(^|[^A-Za-z0-9_./-]|\./|[})]/|\$[A-Za-z_][A-Za-z0-9_]*/)'
end='([^A-Za-z0-9_.-]|$)'
ere_escape() {
  printf '%s' "$1" | sed 's/[][\.*^$+?(){}|/]/\\&/g'
}
entries=()
patterns=()
for entry in "${skip_folders[@]}"; do
  [[ "${entry}" =~ ^[A-Za-z0-9_.][A-Za-z0-9_./-]*/$ ]] || die "not a folder entry: '${entry}'"
  entries+=("${entry}")
  patterns+=("${start}$(ere_escape "${entry%/}")${end}")
done
for entry in "${skip_files[@]}"; do
  [[ "${entry}" =~ ^[A-Za-z0-9_.][A-Za-z0-9_./-]*[A-Za-z0-9_]$ ]] || die "not a file entry: '${entry}'"
  entries+=("${entry}")
  patterns+=("${start}$(ere_escape "${entry}")${end}")
done
entries+=("a ${skip_suffix} file at the root" "a ${skip_suffix} file under ${skip_suffix_folder}")
patterns+=("${start}[A-Za-z0-9_.-]+$(ere_escape "${skip_suffix}")${end}"
  "${start}$(ere_escape "${skip_suffix_folder}")[A-Za-z0-9_./-]*$(ere_escape "${skip_suffix}")${end}")

# The proper parents of the listed paths (the suffix folder counts as one, as it holds suffix files).
parents=()
add_parents() {
  local path="${1%/}" known
  while [[ "${path}" == */* ]]; do
    path="${path%/*}"
    for known in "${parents[@]}"; do
      [ "${known}" = "${path}" ] && continue 2
    done
    parents+=("${path}")
  done
}
for entry in "${skip_folders[@]}" "${skip_files[@]}"; do
  add_parents "${entry}"
done
add_parents "${skip_suffix_folder}x"
for parent in "${parents[@]}"; do
  for input in "${inputs[@]}"; do
    [ "${parent}" = "${input}" ] && continue 2
  done
  entries+=("${parent}, a parent of a listed path")
  patterns+=("${start}$(ere_escape "${parent}")/?([^A-Za-z0-9_./-]|\$)")
done
any="$(IFS='|'; printf '%s' "${patterns[*]}")"

findings=0
finding() {
  printf 'ci-skip-readers: %s\n' "$1" >&2
  findings=$((findings + 1))
}

# Whether a path relative to <root> is listed, under a listed folder, a parent of a listed path or a suffix file.
listed() {
  local path="$1" entry
  [ "${path}" = . ] && return 0
  for entry in "${skip_folders[@]}"; do
    [[ "${path}/" == "${entry}"* ]] && return 0
  done
  for entry in "${skip_files[@]}"; do
    [[ "${path}" == "${entry}" ]] && return 0
  done
  for entry in "${parents[@]}"; do
    [[ "${path}" == "${entry}" ]] && return 0
  done
  [[ "${path}" == *"${skip_suffix}" ]] || return 1
  [[ "${path}" != */* || "${path}" == "${skip_suffix_folder}"* ]]
}

allowed() {
  local file="$1" line="$2" item
  line="${line#"${line%%[![:space:]]*}"}"
  line="${line%"${line##*[![:space:]]}"}"
  for item in "${allow[@]}"; do
    [[ "${item%%|*}" == "${file}" && "${item#*|}" == "${line}" ]] && return 0
  done
  return 1
}

check_line() {
  local file="$1" number="$2" line="$3" exempt="$4" i
  [ "${exempt}" = 1 ] && allowed "${file}" "${line}" && return 0
  for i in "${!entries[@]}"; do
    if [[ "${line}" =~ ${patterns[i]} ]]; then
      finding "${file}:${number}: names ${entries[i]}, on the molecule skip list (ci-skip-decision.sh)"
    fi
  done
}

# The numbers of the lines in the recipes of make's test and test-scenarios targets, one per line: each rule
# header sets the current targets, a recipe line (a tab first) belongs to them, a blank, comment or conditional
# line keeps them, and any other line ends the recipe.
test_recipe_lines() {
  awk '
    /^\t/ { if (intest) print NR; next }
    /^[[:space:]]*(#|$)/ { next }
    /^[[:space:]]*(ifeq|ifneq|ifdef|ifndef|else|endif)([[:space:]]|$)/ { next }
    /^[^:=#[:space:]][^:=#]*:([^=]|$)/ {
      n = split(substr($0, 1, index($0, ":") - 1), targets, /[[:space:]]+/)
      intest = 0
      for (i = 1; i <= n; i++) if (targets[i] == "test" || targets[i] == "test-scenarios") intest = 1
      if (intest) print NR
      next
    }
    { intest = 0 }
  ' "$1"
}

check_file() {
  local file="$1" hits status=0 hit number line recipe=''
  # Binary files are read as text (-a); NUL bytes are dropped. grep's status 1 is no match, above 1 an error.
  hits="$(grep -naE -- "${any}" "${root}/${file}" | tr -d '\000'; exit "${PIPESTATUS[0]}")" || status=$?
  [ "${status}" -le 1 ] || die "cannot read ${file} (grep exited ${status})"
  [ -n "${hits}" ] || return 0
  if [[ "${file}" == Makefile || "${file}" == mk/*.mk ]]; then
    recipe="$(test_recipe_lines "${root}/${file}")" || die "cannot read ${file}"
  fi
  while IFS= read -r hit; do
    number="${hit%%:*}"
    line="${hit#*:}"
    [[ "${line}" =~ ^[[:space:]]*# ]] && continue
    if [[ $'\n'"${recipe}"$'\n' == *$'\n'"${number}"$'\n'* ]]; then
      check_line "${file}" "${number}" "${line}" 0
    else
      check_line "${file}" "${number}" "${line}" 1
    fi
  done <<< "${hits}"
}

check_link() {
  local file="$1" current="$1" target hop resolved hops=0
  while :; do
    hops=$((hops + 1))
    if [ "${hops}" -gt 40 ]; then
      finding "${file}: a symlink chain that loops or runs over 40 hops"
      return
    fi
    target="$(readlink -- "${root}/${current}")" || die "cannot read the symlink ${current}"
    [[ "${target}" == /* ]] || target="$(dirname -- "${root}/${current}")/${target}"
    hop="$(realpath -s -m --relative-to="${root}" -- "${target}")" || die "cannot resolve ${target}"
    if listed "${hop}"; then
      finding "${file}: a symlink to ${hop}, on or above the molecule skip list (ci-skip-decision.sh)"
      return
    fi
    [ -L "${root}/${hop}" ] || break
    current="${hop}"
  done
  if ! resolved="$(realpath -m --relative-to="${root}" -- "${root}/${file}" 2> /dev/null)"; then
    finding "${file}: a symlink chain that does not resolve (a loop)"
    return
  fi
  if listed "${resolved}"; then
    finding "${file}: a symlink to ${resolved}, on or above the molecule skip list (ci-skip-decision.sh)"
  fi
}

for input in "${inputs[@]}"; do
  [ -e "${root}/${input}" ] || [ -L "${root}/${input}" ] || continue
  mapfile -d '' -t paths < <(find "${root}/${input}" \( -type f -o -type l \) -print0 | sort -z)
  wait "$!" || die "find failed in ${input}"
  for path in "${paths[@]}"; do
    file="${path#"${root}/"}"
    [ "${file}" = bootstrap/preseed.cfg ] && continue
    if [ -L "${path}" ]; then
      check_link "${file}"
    else
      check_file "${file}"
    fi
  done
done

if [ "${findings}" -gt 0 ]; then
  printf 'ci-skip-readers: %d mention(s) of the molecule skip list in its inputs: remove the read, take the path off the list, or, for a line that reads nothing, add it whole to the allowlist with its reason\n' "${findings}" >&2
  exit 1
fi
