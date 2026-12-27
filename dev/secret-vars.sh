#!/usr/bin/env bash
# Refuses a secret-named variable set where it would override a value the secrets backend decrypts
# (issue #52, item 12; prds/8-secrets-backend.md): a YAML key whose name contains password, passwd, secret,
# token, private_key or api_key, in any case, in
#   - roles/*/vars/** (role vars outrank the inventory's, so they would win over the decrypted value);
#   - playbooks/** (a play's vars: or a set_fact; playbooks hold no task logic, so any such key is one);
#   - inventories/<name>/** for every inventory but example, outside *.sops.yaml, *.sops.yml and *.sops.json
#     (group_vars and host_vars of inventories/home are where only the encrypted files may name one).
# A secret's name belongs in role defaults (with no real value), inventories/example/ (with a made-up one),
# molecule/ (made-up test values) and the encrypted files. Comments and values are never matched: only a
# mapping key, plain or quoted, at any depth or list item. A set_fact or include_vars inside a role's tasks,
# and real-data names that are not secret-named (a domain, an address), stay with review.
#
# The lint reads the files' text alone: no YAML parser, no Ansible. A failure names the file, its line and
# the key (keys are names, never values; a key with a byte outside [A-Za-z0-9_.-] is not printed).
#
# Usage: dev/secret-vars.sh [<root>]   (default: the current directory; make lint-core runs it from the root)
set -euo pipefail
export LC_ALL=C

root="${1:-.}"
[ -d "${root}" ] || {
  echo >&2 "secret-vars: ${root} is not a directory"
  exit 2
}
cd "${root}"

# A key at the start of a line, after any indentation and list dashes, plain or quoted, followed by a colon and
# a space or the end of the line.
# A plain key starts with no indicator (#, quote, brace, bracket, comma, colon, dash, space) and holds no colon.
readonly plain_key='[^]#"'"'"'{}[,: -][^:]*'
readonly key_re='^[ ]*(-[ ]+)*("([^"]*)"|'"'"'([^'"'"']*)'"'"'|('"${plain_key}"')):([ ]|$)'
readonly secret_re='password|passwd|secret|token|private_key|api_key'

failed=0

check_file() {
  local file="$1" line n=0 key lower
  while IFS= read -r line || [ -n "${line}" ]; do
    n=$((n + 1))
    [[ "${line}" =~ ${key_re} ]] || continue
    key="${BASH_REMATCH[3]}${BASH_REMATCH[4]}${BASH_REMATCH[5]}"
    lower="$(printf '%s' "${key}" | tr '[:upper:]' '[:lower:]')"
    [[ "${lower}" =~ ${secret_re} ]] || continue
    [[ "${key}" =~ ^[A-Za-z0-9_.-]+$ ]] || key='(a key with unexpected characters)'
    echo >&2 "secret-vars: ${file}:${n}: ${key} is a secret-named variable: set it in role defaults or" \
      "inventories/example/ with a made-up value, and its real value in the encrypted file (docs/guides/add-a-secret.md)"
    failed=1
  done <"${file}"
}

# The files to check, NUL-separated.
list_files() {
  local dir
  for dir in roles/*/vars playbooks; do
    [ -d "${dir}" ] || continue
    find "${dir}" -type f \( -name '*.yml' -o -name '*.yaml' \) -print0
  done
  for dir in inventories/*; do
    [ -d "${dir}" ] || continue
    [ "${dir}" != inventories/example ] || continue
    find "${dir}" -type f \( -name '*.yml' -o -name '*.yaml' -o -name '*.json' -o ! -name '*.*' \) \
      ! -name '*.sops.yaml' ! -name '*.sops.yml' ! -name '*.sops.json' -print0
  done
}

count=0
while IFS= read -r -d '' file; do
  count=$((count + 1))
  check_file "${file}"
done < <(list_files)
# The listing's own exit status: a find that failed would otherwise leave files unchecked and pass.
wait "$!" || {
  echo >&2 "secret-vars: cannot list the files to check"
  exit 1
}

if [ "${failed}" -ne 0 ]; then
  echo >&2 "secret-vars: the lint failed"
  exit 1
fi
echo "secret-vars: ${count} file(s), no secret-named variable outside role defaults, inventories/example/ and the encrypted files"
