#!/usr/bin/env bash
# Checks, on the Mac before the cut-over stops the old setup, that the home inventory holds every value the host
# needs (issue #121, docs/guides/cut-over.md step 1, docs/design/cut-over.md). It reads
# inventories/home/host_vars/homeserver/main.yml and the decrypted secrets.sops.yaml together, and reports:
#
#   missing: <dotted key>      a value neither file sets: a role variable without a default, a compose_stacks_env
#                              key or a compose_stacks_secret_files entry a stack reads, or a cut-over value;
#   misplaced: <key>           a top-level key of main.yml that is secret-named (dev/secret-name.sh) or real data:
#                              it belongs in the encrypted file;
#   duplicate: <key>           a top-level key set in both files;
#   placeholder: <dotted key>  a value of either file holding changeme, example.com or a documentation address.
#
# It prints key names only, never a value, on stdout or stderr: yq's own errors, which can quote the input, are
# discarded, and the script prints its own message naming the file's role instead. It prints OK and exits 0 when
# it finds nothing, one line per problem (sorted) and exits 1 otherwise, and exits 2 with a message on stderr
# on a usage error or a file it cannot read.
#
# The secrets file is decrypted with sops into a shell variable only, never into a file. Agents never run this
# form: they never decrypt (CLAUDE.md, Project rules).
#
# yq is mikefarah's v4, through dev/yq.sh (the one on the PATH, from brew install yq, or the pinned release).
# The script is plain bash 3.2 with BSD tools, so it runs the same on macOS and Linux.
#
# Usage: dev/check-home-values.sh   (make check-home-values; needs sops and the age identity)
#        dev/check-home-values.sh --main <file> --secrets-plain <file> [--root <dir>]
#          Test-only (.github/scripts/tests/check-home-values-test.sh): reads a plain stand-in for the decrypted
#          secrets file, never sops. --root is the repository whose roles/, playbooks/ and stacks/ say what is
#          required (default: this script's repository).
set -euo pipefail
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

yq="$("${script_dir}/yq.sh" --print-path)" || fail "no yq: brew install yq, or let dev/yq.sh fetch the pinned one"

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

for role in main secrets; do
  if [ "${role}" = main ]; then text="${main_text}"; else text="${secrets_text}"; fi
  [ "$(yq_text "${text}" 'tag' || true)" = '!!map' ] || fail "the ${role} file is not a YAML mapping"
done

# --- What the two files set ---

# Every dotted path either file sets to a value other than null (a list entry is <list>.<index>), and the
# top-level keys of each.
present="$(
  yq_text "${main_text}" '.. | select(tag != "!!null") | path | join(".")'
  yq_text "${secrets_text}" '.. | select(tag != "!!null") | path | join(".")'
)" || fail "cannot read the files' keys"
main_keys="$(yq_text "${main_text}" 'keys | .[]' | sort -u)" || fail "cannot read the main file's keys"
secrets_keys="$(yq_text "${secrets_text}" 'keys | .[]' | sort -u)" || fail "cannot read the secrets file's keys"

# Succeeds when the lines $1 hold the line $2. A here-string, not a pipe: with pipefail a grep -q that stops
# reading early could fail the pipe.
has_line() {
  grep -Fxq -- "$2" <<<"$1"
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

# A role variable tested with `is defined` or `is not defined` (an assert's `- <name> is defined`, the backup
# role's `backup_destination is not defined`), or named in a quoted key list a role's check loops over
# (`for backup_key in ['backup_source', ...]`), in roles/*/tasks/*.yml, is required unless a role's defaults or
# vars, or a play's vars in playbooks/ (compose_stacks_service_uid and the like, from playbooks/services.yml),
# set it. A dotted name (x.y is defined) is a part of a value, never a variable of its own.
role_variables() {
  awk '
    /^[[:space:]]*#/ { next }
    {
      s = $0
      while (match(s, /[A-Za-z0-9_.]*[A-Za-z_][A-Za-z0-9_]* is (not )?defined/)) {
        tok = substr(s, RSTART, RLENGTH)
        s = substr(s, RSTART + RLENGTH)
        sub(/ is .*/, "", tok)
        if (tok ~ /^[a-z_][a-z0-9_]*$/) print tok
      }
      s = $0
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

# The keys the roles' defaults and vars, and the plays' vars, set: never required of the inventory.
provided_variables() {
  local file
  for file in "${root}"/roles/*/defaults/main.yml "${root}"/roles/*/vars/main.yml; do
    [ -f "${file}" ] || continue
    "${yq}" '(. // {}) | keys | .[]' "${file}" 2>/dev/null || fail "cannot read a role's defaults or vars"
  done
  for file in "${root}"/playbooks/*.yml; do
    [ -f "${file}" ] || continue
    "${yq}" '.[] | (.vars // {}) | keys | .[]' "${file}" 2>/dev/null || fail "cannot read a playbook's vars"
  done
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

provided="$(provided_variables | sort -u)"
for name in $(role_variables); do
  has_line "${provided}" "${name}" && continue
  is_set "${name}" || report "missing: ${name}"
done

for compose in "${root}"/stacks/*/compose.yaml; do
  [ -f "${compose}" ] || continue
  stack="$(basename "$(dirname "${compose}")")"
  for key in $(stack_variables "${compose}"); do
    case " ${compose_role_keys} " in *" ${key} "*) continue ;; esac
    is_set "compose_stacks_env.${stack}.${key}" || report "missing: compose_stacks_env.${stack}.${key}"
  done
  # Each top-level secrets: entry is a file compose_stacks_secret_files.<stack> lists by name.
  secret_names="$("${yq}" '.secrets // {} | keys | .[]' "${compose}" 2>/dev/null)" ||
    fail "cannot read a stack's compose.yaml"
  if [ -n "${secret_names}" ]; then
    listed="$(
      yq_text "${secrets_text}" ".compose_stacks_secret_files.\"${stack}\"[]? | .name // \"\""
      yq_text "${main_text}" ".compose_stacks_secret_files.\"${stack}\"[]? | .name // \"\""
    )" || true
    for secret in ${secret_names}; do
      has_line "${listed}" "${secret}" ||
        report "missing: compose_stacks_secret_files.${stack}.${secret}"
    done
  fi
done

# The cut-over's own values (docs/guides/cut-over.md, step 1), a hand list: values a role's default would let
# pass, or that only the cut-over needs. The two lists must be set and hold at least one entry.
for name in backup_restore_executables backup_restore_ownership_exceptions; do
  is_set "${name}.0" || report "missing: ${name}"
done
for name in users_service_uid users_service_gid users_appdata_gid backup_destination \
  compose_stacks_media_net_subnet compose_stacks_proxy_net_subnet compose_stacks_proxy_net_ip_range \
  compose_stacks_env.home_automation.HA_SERIAL_DEVICE compose_stacks_env.media.MEDIA_ROOT; do
  is_set "${name}" || report "missing: ${name}"
done

# --- Keys in the wrong file ---

# Real data that is not secret-named (inventories/example/host_vars/homeserver.yml marks each "Encrypted", D2,
# ADR 0015), a hand list: it belongs in the encrypted file too. compose_stacks_env holds domains and addresses.
readonly real_data_keys='pull_notify_command users_admin_name ssh_allow_users dotfiles_user dotfiles_git_name
dotfiles_git_email dotfiles_ssh_aliases mounts_shares mounts_smb_username backup_destination backup_log_dir
compose_stacks_media_net_subnet compose_stacks_proxy_net_subnet compose_stacks_proxy_net_ip_range
compose_stacks_env'
# The inventory's names are read line by line, never split by the shell or expanded as a pattern.
while IFS= read -r key; do
  [ -n "${key}" ] || continue
  if is_secret_name "${key}"; then
    report "misplaced: ${key}"
    continue
  fi
  case " $(printf '%s' "${real_data_keys}" | tr '\n' ' ') " in
  *" ${key} "*) report "misplaced: ${key}" ;;
  esac
done <<<"${main_keys}"

while IFS= read -r key; do
  [ -n "${key}" ] || continue
  report "duplicate: ${key}"
done < <(comm -12 <(printf '%s\n' "${main_keys}") <(printf '%s\n' "${secrets_keys}"))

# --- Placeholders left in: a string value holding a test or documentation value, by its dotted path ---

readonly placeholder_re='(?i)changeme|example\\.com|192\\.0\\.2\\.|198\\.51\\.100\\.|203\\.0\\.113\\.'
placeholders="$(
  for text in "${main_text}" "${secrets_text}"; do
    yq_text "${text}" ".. | select(tag == \"!!str\") | select(test(\"${placeholder_re}\")) | path | join(\".\")"
  done
)" || fail "cannot read the files' values"
while IFS= read -r path; do
  [ -n "${path}" ] || continue
  report "placeholder: ${path}"
done <<<"${placeholders}"

if [ -z "${problems}" ]; then
  echo OK
  exit 0
fi
printf '%s' "${problems}" | sort -u
exit 1
