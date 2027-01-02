#!/usr/bin/env bash
# Checks, on the Mac before the cut-over stops the old setup, that the home inventory holds every value the host
# needs (issue #121, docs/guides/cut-over.md step 1, docs/design/cut-over.md). It reads
# inventories/home/host_vars/homeserver/main.yml and the decrypted secrets.sops.yaml together, and reports:
#
#   missing: <dotted key>      a value neither file sets: a role variable without a default, a variable a play
#                              reads (below), a compose_stacks_env
#                              key or a compose_stacks_secret_files entry a stack reads, a field of a secret file
#                              entry (content, owner, group, mode), or a cut-over value;
#   misplaced: <dotted key>    a key of main.yml, at any depth, that is secret-named (dev/secret-name.sh), or a
#                              top-level key of real data: it belongs in the encrypted file;
#   duplicate: <key>           a top-level key set in both files;
#   placeholder: <dotted key>  a value of either file holding changeme, example.com or a documentation address;
#   rule: <keys> (<task>)      once none of the above is found, a check of the compose_stacks role that needs no
#                              host and would refuse the values at the next ansible-pull run, by the keys its
#                              message names and the role's task (dev/check-home-values-rules.py, issue #157).
#
# A variable a play's vars: read counts as required unless the plays' vars or playbooks/group_vars/all.yml set
# it: a role's default is not visible in another play (issue #145).
#
# The missing: lines cover the proxy stack's HOST_LAN_ADDRESSES, TRAEFIK_WG_ADDRESS_V4 and TRAEFIK_WG_ADDRESS_V6
# (issue #148) as every key its compose.yaml reads.
#
# It prints key names only, never a value, on stdout or stderr: yq's own errors, which can quote the input, are
# discarded, and the script prints its own message naming the file's role instead. It prints OK and exits 0 when
# it finds nothing, one line per problem (sorted) and exits 1 otherwise, and exits 2 with a message on stderr
# on a usage error, a file it cannot read or a stack the compose_stacks role would refuse.
#
# The secrets file is decrypted with sops into a shell variable only, never into a file, and nothing goes through
# a here-string (bash 3.2 writes one to a temporary file). Agents never run this form: they never decrypt
# (CLAUDE.md, Project rules).
#
# yq is mikefarah's v4. The maintainer's run, which hands yq the decrypted text, uses only the one on the PATH
# (brew install yq), never a binary from the workspace's cache; the test-only form may use dev/yq.sh's pinned
# release (the VM and CI have no yq). The script is plain bash 3.2 with BSD tools, so it runs the same on macOS
# and Linux. The role's checks run in the Python of the ansible-playbook on the PATH (brew install ansible on the
# Mac; the pinned install of tools/requirements.txt in the VM and CI), ansible-core 2.19 or later.
#
# Usage: dev/check-home-values.sh   (make check-home-values; needs sops, yq, ansible and the age identity)
#        dev/check-home-values.sh --main <file> --secrets-plain <file> [--root <dir>]
#          Test-only (.github/scripts/tests/check-home-values-test.sh): reads a plain stand-in for the decrypted
#          secrets file, never sops. --root is the repository whose roles/, playbooks/ and stacks/ say what is
#          required (default: this script's repository).
set -euo pipefail
# Never traced, whatever the caller's shell sets: the decrypted text lives in this script's variables.
set +x
unset BASH_XTRACEFD
export LC_ALL=C

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${script_dir}/.." && pwd)"

# shellcheck source=dev/secret-name.sh
. "${script_dir}/secret-name.sh"

# The messages on stderr hold no value, and no common word a value could be either: the tests look for every
# fixture value in both streams.
usage() {
  echo >&2 "check-home-values: $*; run it with no option (the header of dev/check-home-values.sh lists the" \
    "test-only options)"
  exit 2
}

fail() {
  echo >&2 "check-home-values: $*"
  exit 2
}

main_file=""
secrets_plain=""
root=""
real=1
while [ "$#" -gt 0 ]; do
  case "$1" in
  --main | --secrets-plain | --root)
    [ "$#" -ge 2 ] || usage "$1 needs a value"
    case "$1" in
    --main) main_file="$2" ;;
    --secrets-plain) secrets_plain="$2" ;;
    --root) root="$2" ;;
    esac
    real=0
    shift 2
    ;;
  *) usage "unknown argument" ;;
  esac
done
if [ "${real}" -eq 0 ] && { [ -z "${main_file}" ] || [ -z "${secrets_plain}" ]; }; then
  usage "--main and --secrets-plain go together"
fi
root="${root:-${repo_root}}"
[ -d "${root}/roles" ] && [ -d "${root}/stacks" ] || fail "the repository folder given has no roles/ or stacks/"

if [ "${real}" -eq 1 ]; then
  # The decrypted text goes to the maintainer's own yq alone, never to a binary from the workspace's cache.
  yq="$("${script_dir}/yq.sh" --print-path-only 2>/dev/null)" ||
    fail "no mikefarah yq v4 on the PATH: brew install yq (the check never hands decrypted text to the pinned copy)"
else
  yq="$("${script_dir}/yq.sh" --print-path)" || fail "no yq: brew install yq, or let dev/yq.sh fetch the pinned one"
fi

# Reads a file into stdout, or stops naming its role (never its content).
read_file() {
  local role="$1" file="$2"
  [ -f "${file}" ] && [ -r "${file}" ] || fail "cannot read the ${role} file"
  cat "${file}" 2>/dev/null || fail "cannot read the ${role} file"
}

if [ "${real}" -eq 1 ]; then
  host_vars="${repo_root}/inventories/home/host_vars/homeserver"
  main_text="$(read_file main "${host_vars}/main.yml")"
  [ -r "${host_vars}/secrets.sops.yaml" ] || fail "cannot read the secrets file"
  command -v sops >/dev/null || fail "no sops: brew install sops"
  # Decrypted into this variable alone, never a file; sops's own errors are not shown.
  secrets_text="$(sops decrypt "${host_vars}/secrets.sops.yaml" 2>/dev/null)" ||
    fail "sops could not decrypt the secrets file (is the age identity in place?)"
else
  main_text="$(read_file main "${main_file}")"
  secrets_text="$(read_file secrets "${secrets_plain}")"
fi

# Runs a yq expression on a document held in a variable; yq's errors are discarded (they may quote the input).
yq_text() {
  local text="$1" expr="$2"
  printf '%s\n' "${text}" | "${yq}" "${expr}" 2>/dev/null
}

# Prints the lines $1 holds, one per line, for a `while IFS= read -r` loop fed by process substitution: never a
# here-string, never the shell's word splitting or pattern expansion.
lines() {
  [ -z "$1" ] || printf '%s\n' "$1"
}

for role in main secrets; do
  if [ "${role}" = main ]; then text="${main_text}"; else text="${secrets_text}"; fi
  [ "$(yq_text "${text}" 'tag' || true)" = '!!map' ] || fail "the ${role} file is not a YAML mapping"
done

# --- What the two files set ---

# Every dotted path either file sets to a value other than null (a list entry is <list>.<index>), and the
# top-level keys of each. Each yq run is captured on its own, so a failure of either stops the script.
readonly set_paths_expr='.. | select(tag != "!!null") | path | join(".")'
main_present="$(yq_text "${main_text}" "${set_paths_expr}")" || fail "cannot read the main file's keys"
secrets_present="$(yq_text "${secrets_text}" "${set_paths_expr}")" || fail "cannot read the secrets file's keys"
present="${main_present}
${secrets_present}"
main_keys="$(yq_text "${main_text}" 'keys | .[]')" || fail "cannot read the main file's keys"
main_keys="$(lines "${main_keys}" | sort -u)"
secrets_keys="$(yq_text "${secrets_text}" 'keys | .[]')" || fail "cannot read the secrets file's keys"
secrets_keys="$(lines "${secrets_keys}" | sort -u)"

# Succeeds when the lines $1 hold the line $2, in bash alone (the quoted $2 is a literal, never a pattern).
has_line() {
  local nl='
'
  case "${nl}$1${nl}" in
  *"${nl}$2${nl}"*) return 0 ;;
  esac
  return 1
}

is_set() {
  has_line "${present}" "$1"
}

problems=""
report() {
  problems="${problems}$1
"
}

# --- What is required ---

# A role variable tested with `is defined` or `is not defined` in an expression (an assert's `- <name> is
# defined`, the backup role's `backup_destination is not defined`), or named in a quoted key list a role's check
# loops over (`for backup_key in ['backup_source', ...]`), in roles/*/tasks/*.yml, is required unless a role's
# defaults or vars, or a play's vars in playbooks/ (compose_stacks_service_uid and the like, from
# playbooks/services.yml), set it. A dotted name (x.y is defined) is a part of a value, never a variable of its
# own. Text is not an expression: a comment (a whole line, a trailing one, a Jinja {# #}) and the value of a
# name:, msg:, fail_msg: or success_msg: key, with the lines indented below it, count for nothing.
role_variables() {
  awk '
    FNR == 1 { inlist = 0; text_indent = -1 }
    {
      s = $0
      # Inside a text value: its more indented lines, and blank ones, belong to it.
      if (text_indent >= 0) {
        if (s ~ /^[[:space:]]*$/) next
        match(s, /^ */)
        if (RLENGTH > text_indent) next
        text_indent = -1
      }
      if (match(s, /^ *(- )?(name|msg|fail_msg|success_msg):/)) {
        match(s, /^ *(- )?/)
        text_indent = RLENGTH
        next
      }
      if (s ~ /^[[:space:]]*#/) next
      gsub(/\{#.*#\}/, "", s)
      sub(/[[:space:]]#.*$/, "", s)
      line = s
      while (match(s, /[A-Za-z0-9_.]*[A-Za-z_][A-Za-z0-9_]* is (not )?defined/)) {
        tok = substr(s, RSTART, RLENGTH)
        s = substr(s, RSTART + RLENGTH)
        sub(/ is .*/, "", tok)
        if (tok ~ /^[a-z_][a-z0-9_]*$/) print tok
      }
      s = line
      if (!inlist && match(s, /for [a-z_][a-z0-9_]* in \[/)) {
        inlist = 1
        s = substr(s, RSTART + RLENGTH)
      }
      if (inlist) {
        end = index(s, "]")
        if (end) s = substr(s, 1, end - 1)
        # Only the role'\''s own variables: a list of an entry'\''s fields (owner, group) names none.
        role = FILENAME
        sub(/\/tasks\/[^\/]*$/, "", role)
        sub(/.*\//, "", role)
        while (match(s, /'\''[a-z_][a-z0-9_]*'\''/)) {
          tok = substr(s, RSTART + 1, RLENGTH - 2)
          s = substr(s, RSTART + RLENGTH)
          if (index(tok, role "_") == 1) print tok
        }
        if (end) inlist = 0
      }
    }
  ' "${root}"/roles/*/tasks/*.yml | sort -u
}

# The keys the roles' defaults and vars, the plays' vars and playbooks/group_vars/all.yml set: never required of
# the inventory (for a role's own variables).
provided_variables() {
  local file
  for file in "${root}"/roles/*/defaults/main.yml "${root}"/roles/*/vars/main.yml; do
    [ -f "${file}" ] || continue
    "${yq}" '(. // {}) | keys | .[]' "${file}" 2>/dev/null || fail "cannot read a role's defaults or vars"
  done
  play_vars_keys || fail "cannot read a playbook's vars"
  group_vars_keys || fail "cannot read playbooks/group_vars/all.yml"
}

# The keys of the plays' own vars in playbooks/*.yml.
play_vars_keys() {
  local file
  for file in "${root}"/playbooks/*.yml; do
    [ -f "${file}" ] || continue
    "${yq}" '.[] | (.vars // {}) | keys | .[]' "${file}" 2>/dev/null || return 1
  done
}

# The keys playbooks/group_vars/all.yml sets, which every play sees (docs/design/roles-and-playbooks.md, "Values
# more than one play reads").
group_vars_keys() {
  local file="${root}/playbooks/group_vars/all.yml"
  [ -f "${file}" ] || return 0
  "${yq}" '(. // {}) | keys | .[]' "${file}" 2>/dev/null
}

# The variables a play's vars read in their templates ({{ users_service_name }} in playbooks/services.yml): a
# role's defaults are not visible in another play, so each is required of the inventory unless
# playbooks/group_vars/all.yml or the play's own vars set it (issue #145). Inside each {{ }}, quoted strings,
# filters and tests (after | or is), keyword arguments (attribute=) and attributes (.path) are dropped; what is
# left that looks like a name is a variable, but for Jinja's own words.
play_read_variables() {
  local file
  for file in "${root}"/playbooks/*.yml; do
    [ -f "${file}" ] || continue
    "${yq}" '.[] | (.vars // {}) | .. | select(tag == "!!str")' "${file}" 2>/dev/null || return 1
  done | awk '
    {
      s = $0
      while (match(s, /\{\{[^}]*\}\}/)) {
        e = substr(s, RSTART + 2, RLENGTH - 4)
        s = substr(s, RSTART + RLENGTH)
        gsub(/'\''[^'\'']*'\''/, "", e)
        gsub(/"[^"]*"/, "", e)
        gsub(/\|[[:space:]]*[A-Za-z_][A-Za-z0-9_.]*/, "", e)
        gsub(/[[:space:]]is[[:space:]]+(not[[:space:]]+)?[A-Za-z_][A-Za-z0-9_.]*/, "", e)
        gsub(/[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=/, "", e)
        gsub(/\.[A-Za-z_][A-Za-z0-9_]*/, "", e)
        while (match(e, /[A-Za-z_][A-Za-z0-9_]*/)) {
          tok = substr(e, RSTART, RLENGTH)
          e = substr(e, RSTART + RLENGTH)
          if (tok !~ /^(and|or|not|in|if|else|true|false|none|True|False|None)$/) print tok
        }
      }
    }
  ' | sort -u
}

# The variables a stack's compose.yaml reads, by the role's own rule: compose_stacks's "Check each stack's
# variables and secret files" (roles/compose_stacks/tasks/main.yml, the scan in vars/main.yml's
# compose_stacks_variable_problems). The file is read as YAML and scanned as JSON, so no comment counts; $$ is
# Compose's literal $, never a reference; $NAME, ${NAME} and ${NAME:?message} are. PUID, PGID, APPDATA and
# DOCKER_GID are the role's own .env lines (compose_stacks_env_reserved), never the inventory's. The two scans
# must stay in step: change one, change the other.
readonly compose_role_keys='PUID PGID APPDATA DOCKER_GID'
stack_variables() {
  local json
  json="$("${yq}" -o=json '.' "$1" 2>/dev/null)" || fail "cannot read a stack's compose.yaml"
  # shellcheck disable=SC2016 # literal $ and {: the characters to match and to delete
  printf '%s\n' "${json}" | sed 's/\$\$//g' | { grep -oE '\$\{?[A-Za-z_][A-Za-z0-9_]*' || true; } | tr -d '${' | sort -u
}

provided="$(provided_variables | sort -u)" || fail "cannot read the roles' defaults and vars"
required="$(role_variables)" || fail "cannot read the roles' tasks"
while IFS= read -r name; do
  [ -n "${name}" ] || continue
  has_line "${provided}" "${name}" && continue
  is_set "${name}" || report "missing: ${name}"
done < <(lines "${required}")

# A play's reads are never covered by a role's defaults (issue #145): only by the plays' vars, the inventory or
# playbooks/group_vars/all.yml.
play_provided="$({ play_vars_keys && group_vars_keys; } | sort -u)" ||
  fail "cannot read the playbooks' vars or playbooks/group_vars/all.yml"
play_required="$(play_read_variables)" || fail "cannot read a playbook's vars"
while IFS= read -r name; do
  [ -n "${name}" ] || continue
  has_line "${play_provided}" "${name}" && continue
  is_set "${name}" || report "missing: ${name}"
done < <(lines "${play_required}")

# A secret's name in a stack, by the compose_stacks role's rule (compose_stacks_mounted_file_name_pattern in
# roles/compose_stacks/vars/main.yml): the role refuses any other, so the stack is wrong, not the inventory.
readonly stack_secret_name_re='^[A-Za-z0-9_][A-Za-z0-9_.-]*$'

# The names of the secret files a stack's entry lists in either file, one per line.
listed_secret_files() {
  local stack="$1" expr from_main from_secrets
  expr=".compose_stacks_secret_files.\"${stack}\"[]? | .name // \"\""
  from_main="$(yq_text "${main_text}" "${expr}")" || fail "cannot read the main file's secret files"
  from_secrets="$(yq_text "${secrets_text}" "${expr}")" || fail "cannot read the secrets file's secret files"
  printf '%s\n%s\n' "${from_main}" "${from_secrets}"
}

# Every secret name a stack's compose.yaml declares, as <stack><TAB><name> lines (filled by the loop below).
declared_secrets=""

for compose in "${root}"/stacks/*/compose.yaml; do
  [ -f "${compose}" ] || continue
  stack="$(basename "$(dirname "${compose}")")"
  keys="$(stack_variables "${compose}")" || fail "cannot read the stack ${stack}'s compose.yaml"
  while IFS= read -r key; do
    [ -n "${key}" ] || continue
    case " ${compose_role_keys} " in *" ${key} "*) continue ;; esac
    is_set "compose_stacks_env.${stack}.${key}" || report "missing: compose_stacks_env.${stack}.${key}"
  done < <(lines "${keys}")
  # Each top-level secrets: entry is a file compose_stacks_secret_files.<stack> lists by name.
  secret_names="$("${yq}" '.secrets // {} | keys | .[]' "${compose}" 2>/dev/null)" ||
    fail "cannot read the stack ${stack}'s compose.yaml"
  [ -n "${secret_names}" ] || continue
  listed="$(listed_secret_files "${stack}")" || fail "cannot read the files' secret files"
  while IFS= read -r secret; do
    [ -n "${secret}" ] || continue
    [[ "${secret}" =~ ${stack_secret_name_re} ]] ||
      fail "the stack ${stack}'s compose.yaml has a secret name the compose_stacks role refuses (letters, digits, _, . and -)"
    declared_secrets="${declared_secrets}${stack}	${secret}
"
    has_line "${listed}" "${secret}" ||
      report "missing: compose_stacks_secret_files.${stack}.${secret}"
  done < <(lines "${secret_names}")
done

# Each compose_stacks_secret_files.<stack> entry, in either file, needs every field the role writes the file
# with (roles/compose_stacks): reported by the entry's name only when that name is one of the secret names the
# stack's compose.yaml declares (declared_secrets), and otherwise by the entry's 0-based index in the list. Any
# other name, which may be a secret pasted into the wrong field, is never printed. yq emits each entry as
# <index><TAB><name><TAB><stack>, with / for a name that is not a string of the role's rule (stack_secret_name_re,
# which / never fits), so the membership test runs in bash alone and no inventory value reaches a command line.
# The stack key is emitted only when it matches stack_key_re, and / otherwise; it is then printed only when it is
# a stacks/<stack>/ folder, and as the fixed word <unknown stack> otherwise (issue #123): a future stack's key, or
# a key pasted with a value, is never echoed. stack_key_re is the role's compose_stacks_name_pattern
# (roles/compose_stacks/vars/main.yml) in Go's regexp, which yq's test uses: $ without the m flag ends the text.
readonly stack_key_re='^[a-z0-9][a-z0-9_-]*$'
for field in content owner group mode; do
  expr="(.compose_stacks_secret_files // {}) | select(tag == \"!!map\") | to_entries | .[]
    | ((.key | select(tag == \"!!str\" and test(\"${stack_key_re}\"))) // \"/\") as \$s
    | .value | select(tag == \"!!seq\") | to_entries | .[]
    | select((.value | tag) != \"!!map\" or .value.${field} == null)
    | (.key | tostring) + \"\t\" + ((.value | select(tag == \"!!map\") | .name
        | select(tag == \"!!str\" and test(\"${stack_secret_name_re}\"))) // \"/\") + \"\t\" + \$s"
  for role in main secrets; do
    if [ "${role}" = main ]; then text="${main_text}"; else text="${secrets_text}"; fi
    entries="$(yq_text "${text}" "${expr}")" || fail "cannot read the ${role} file's secret files"
    while IFS=$'\t' read -r index name stack; do
      [ -n "${index}" ] || continue
      if [ "${stack}" = / ] || [ ! -d "${root}/stacks/${stack}" ]; then
        report "missing: compose_stacks_secret_files.<unknown stack>.${index}.${field}"
      elif [ "${name}" != / ] && has_line "${declared_secrets}" "${stack}	${name}"; then
        report "missing: compose_stacks_secret_files.${stack}.${name}.${field}"
      else
        report "missing: compose_stacks_secret_files.${stack}.${index}.${field}"
      fi
    done < <(lines "${entries}")
  done
done

# The cut-over's own values (docs/guides/cut-over.md, step 1), a hand list: values a role's default would let
# pass, or that only the cut-over needs. The lists must be set and hold at least one entry.
# compose_stacks_secret_file_groups.monitoring is the group telegraf reads the monitoring stack's secret files
# by: the role's default ({}, roles/compose_stacks/defaults/main.yml) passes, and the check in
# roles/compose_stacks/vars/main.yml (compose_stacks_secret_file_groups) only refuses a file whose group it lacks.
for name in backup_restore_executables backup_restore_ownership_exceptions compose_stacks_secret_file_groups.monitoring; do
  is_set "${name}.0" || report "missing: ${name}"
done
for name in users_service_uid users_service_gid users_appdata_gid backup_destination \
  compose_stacks_media_net_subnet compose_stacks_proxy_net_subnet compose_stacks_proxy_net_ip_range \
  compose_stacks_env.home_automation.HA_SERIAL_DEVICE compose_stacks_env.media.MEDIA_ROOT; do
  is_set "${name}" || report "missing: ${name}"
done

# --- Keys in the wrong file ---

# A secret-named key at any depth of main.yml, by its dotted path (the rule applies to the key itself, the last
# component, so a secret-named key's children are not reported again).
# shellcheck disable=SC2016 # $p is a yq variable, not the shell's
main_key_paths="$(yq_text "${main_text}" \
  '.. | select(tag == "!!map") | path as $p | keys | .[] | ($p + [.]) | join(".")')" ||
  fail "cannot read the main file's keys"
while IFS= read -r path; do
  [ -n "${path}" ] || continue
  if is_secret_name "${path##*.}"; then report "misplaced: ${path}"; fi
done < <(lines "${main_key_paths}")

# Real data that is not secret-named (inventories/example/host_vars/homeserver.yml marks each "Encrypted", D2,
# ADR 0015), a hand list of top-level keys: it belongs in the encrypted file too. compose_stacks_env holds
# domains and addresses.
readonly real_data_keys='pull_notify_command users_admin_name ssh_allow_users dotfiles_user dotfiles_git_name
dotfiles_git_email dotfiles_ssh_aliases mounts_shares mounts_smb_username backup_destination backup_log_dir
compose_stacks_media_net_subnet compose_stacks_proxy_net_subnet compose_stacks_proxy_net_ip_range
compose_stacks_env'
# shellcheck disable=SC2086 # the script's own hand list, split on purpose; it holds no pattern characters
real_data_lines="$(printf '%s\n' ${real_data_keys})"
while IFS= read -r key; do
  [ -n "${key}" ] || continue
  if has_line "${real_data_lines}" "${key}"; then report "misplaced: ${key}"; fi
done < <(lines "${main_keys}")

while IFS= read -r key; do
  [ -n "${key}" ] || continue
  report "duplicate: ${key}"
done < <(comm -12 <(lines "${main_keys}") <(lines "${secrets_keys}"))

# --- Placeholders left in: a string value holding a test or documentation value, by its dotted path ---

readonly placeholder_re='(?i)changeme|example\\.com|192\\.0\\.2\\.|198\\.51\\.100\\.|203\\.0\\.113\\.'
readonly placeholder_expr=".. | select(tag == \"!!str\") | select(test(\"${placeholder_re}\")) | path | join(\".\")"
main_placeholders="$(yq_text "${main_text}" "${placeholder_expr}")" || fail "cannot read the main file's values"
secrets_placeholders="$(yq_text "${secrets_text}" "${placeholder_expr}")" ||
  fail "cannot read the secrets file's values"
while IFS= read -r path; do
  [ -n "${path}" ] || continue
  report "placeholder: ${path}"
done < <(lines "${main_placeholders}" && lines "${secrets_placeholders}")

# --- The compose_stacks role's own value checks ---

# The role's checks that need no host, run by dev/check-home-values-rules.py from the role's own tasks with
# ansible-core's templating library: the one source of the rules (issue #157, docs/design/compose-stacks.md).
# They run once the checks above found nothing, as the role reads complete values: a missing value, a
# placeholder or a key in the wrong file is reported alone, first. A failed check is a "rule:" line naming the
# keys of the role's message and the role's task, never a value. The Python is the one ansible-playbook runs
# with (the VM's and CI's pinned install, brew's ansible on the Mac). The two documents reach it on stdin alone,
# each after its length in bytes (LC_ALL=C: ${#} counts bytes), never through a file or an argument. Only its
# rule: lines count: anything else it prints (an Ansible warning) is dropped, with its stderr.
ansible_python() {
  local playbook line
  playbook="$(command -v ansible-playbook 2>/dev/null)" || return 1
  IFS= read -r line < "${playbook}" || return 1
  case "${line}" in
  '#!/usr/bin/env '*) line="$(command -v "${line#\#!/usr/bin/env }")" || return 1 ;;
  '#!/'*) line="${line#\#!}" ;;
  *) return 1 ;;
  esac
  case "${line}" in
  *' '*) line="${line%% *}" ;;
  esac
  [ -x "${line}" ] || return 1
  printf '%s\n' "${line}"
}

if [ -z "${problems}" ]; then
  python="$(ansible_python)" ||
    fail "no ansible-playbook of ansible-core 2.19 or later on the PATH (brew install ansible)"
  rules="$(printf '%s\n%s%s\n%s' "${#main_text}" "${main_text}" "${#secrets_text}" "${secrets_text}" |
    "${python}" -I "${script_dir}/check-home-values-rules.py" "${root}" 2>/dev/null)" ||
    fail "the compose_stacks role's checks could not be run (ansible-core 2.19 or later?)"
  while IFS= read -r line; do
    case "${line}" in
    'rule: '*) report "${line}" ;;
    esac
  done < <(lines "${rules}")
fi

if [ -z "${problems}" ]; then
  echo OK
  exit 0
fi
printf '%s' "${problems}" | sort -u
exit 1
