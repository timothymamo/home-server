#!/usr/bin/env bash
# Refuses a secret-named variable set where it would override a value the secrets backend decrypts
# (issue #52, item 12; issue #59, item 1; prds/8-secrets-backend.md): a variable whose name contains password,
# passwd, passphrase, secret, token, credential, private_key, api_key or apikey, or has pass as a whole component
# (db_pass), in any case, in
#   - roles/*/vars/** (role vars outrank the inventory's, so they would win over the decrypted value);
#   - playbooks/** (a play's vars: or a set_fact; playbooks hold no task logic, so any such key is one);
#   - inventories/<name>/** for every inventory but example, outside *.sops.yaml, *.sops.yml and *.sops.json
#     (group_vars and host_vars of inventories/home are where only the encrypted files may name one), INI
#     inventories (*.ini and files without an extension outside group_vars/ and host_vars/, where a file
#     without an extension is YAML) included.
# A secret's name belongs in role defaults (with no real value), inventories/example/ (with a made-up one),
# molecule/ (made-up test values) and the encrypted files. Comments and values are never matched: a variable is
# a mapping key, plain or quoted, at any depth or list item; a key of a flow mapping ({x_password: ...}); or the
# name of a name=value pair at the start of a line or after a space (set_fact: x_token=..., an INI inventory's
# x_password=... or host1 x_token=...). A set_fact or include_vars inside a role's tasks, a vars_files or
# include_vars that names another file, a symlink to a file elsewhere, and real-data names that are not
# secret-named (a domain, an address), stay with review (prds/8-secrets-backend.md).
#
# The lint reads the files' text alone: no YAML parser, no Ansible. A failure names the file, its line and
# the key (keys are names, never values; a key with a byte outside [A-Za-z0-9_.-] is not printed, and every byte
# of the file's path outside [A-Za-z0-9._/-] is shown as ?).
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

# A key at the start of a line, after any indentation and list dashes: a quoted key followed by a colon, with or
# without a space after it ("x_password":"changeme", as JSON writes it), or a plain key followed by a colon and a
# space, a tab (x_password:<tab>changeme, which Ansible's libyaml loader accepts) or the end of the line.
# Both may have spaces or tabs before the colon (x_password : changeme); they are outside the captured key, so
# the name printed is x_password.
# A plain key starts with no indicator (#, quote, brace, bracket, comma, colon, dash, space), holds no colon and
# ends with no space or tab.
readonly plain_key='[^]#"'"'"'{}[,: -]([^:]*[^:[:blank:]])?'
readonly key_re='^[ ]*(-[ ]+)*("([^"]*)"[[:blank:]]*:|'"'"'([^'"'"']*)'"'"'[[:blank:]]*:|('"${plain_key}"')[[:blank:]]*:([[:blank:]]|$))'
# A key of a flow mapping: after its opening brace or a comma, plain or quoted, followed by a colon. Spaces or
# tabs may come after the brace or comma, before the colon (outside the captured key) and after it, for a plain
# key and a quoted one alike ({x_password:changeme}, {x_password : changeme}, {"x_password":"changeme"}).
readonly flow_key_re='[{,][[:blank:]]*("([^"]*)"[[:blank:]]*|'"'"'([^'"'"']*)'"'"'[[:blank:]]*|([A-Za-z0-9_.-]+)[[:blank:]]*):'
# The name of a name=value pair (set_fact: x=..., an INI inventory's lines), at the start of the line or after a
# space or tab. Unspaced, any = ends the name (x_password==changeme: Ansible's INI parser splits on the first =).
# In YAML, spaced (x_password = changeme, spaces or tabs), a == is a comparison (when: x == y), never a name.
readonly equals_key_re='(^|[[:space:]])([A-Za-z0-9_.-]+)(=|[[:blank:]]+=([^=]|$))'
# In an INI inventory there is no comparison: Ansible's INI parser splits on the first = however it is spaced,
# so x_password == changeme sets x_password (to "= changeme").
readonly ini_equals_key_re='(^|[[:space:]])([A-Za-z0-9_.-]+)[[:blank:]]*='
# pass alone only as a whole component of the name (db_pass, not compass or bypass).
readonly secret_re='password|passwd|passphrase|secret|token|credential|private_key|api_key|apikey|(^|[_.-])pass([_.-]|$)'

failed=0

# A path with every byte outside [A-Za-z0-9._/-] shown as ?, as sops-encrypted-values.sh's shown_name does: a
# control character or line break in a file name never reaches the log.
shown_name() {
  printf '%s' "${1//[^A-Za-z0-9._\/-]/?}"
}

# Reports the key when its name is secret-named.
check_key() {
  local shown="$1" n="$2" key="$3" lower
  lower="$(printf '%s' "${key}" | tr '[:upper:]' '[:lower:]')"
  [[ "${lower}" =~ ${secret_re} ]] || return 0
  [[ "${key}" =~ ^[A-Za-z0-9_.-]+$ ]] || key='(a key with unexpected characters)'
  echo >&2 "secret-vars: ${shown}:${n}: ${key} is a secret-named variable: set it in role defaults or" \
    "inventories/example/ with a made-up value, and its real value in the encrypted file (docs/guides/add-a-secret.md)"
  failed=1
}

check_file() {
  local file="$1" line n=0 rest match key shown eq_re="${equals_key_re}" ini=0
  shown="$(shown_name "${file}")"
  # An INI inventory (list_files lists *.ini and files with no extension) has no comparisons to leave alone. A
  # file with no extension in group_vars/ or host_vars/ is YAML (Ansible reads it as such), never INI.
  if [[ "${file}" == *.ini || "${file##*/}" != *.* ]] &&
    [[ "/${file}" != */group_vars/* && "/${file}" != */host_vars/* ]]; then
    ini=1
    eq_re="${ini_equals_key_re}"
  fi
  while IFS= read -r line || [ -n "${line}" ]; do
    n=$((n + 1))
    # A comment line is never matched: # in any file, and ; in an INI inventory too.
    [[ "${line}" =~ ^[[:space:]]*# ]] && continue
    [[ "${ini}" -eq 1 && "${line}" =~ ^[[:space:]]*\; ]] && continue
    if [[ "${line}" =~ ${key_re} ]]; then
      check_key "${shown}" "${n}" "${BASH_REMATCH[3]}${BASH_REMATCH[4]}${BASH_REMATCH[5]}"
    fi
    # Every match in turn: check_key's own match resets BASH_REMATCH, so the match and key are kept first.
    rest="${line}"
    while [[ "${rest}" =~ ${flow_key_re} ]]; do
      match="${BASH_REMATCH[0]}"
      key="${BASH_REMATCH[2]}${BASH_REMATCH[3]}${BASH_REMATCH[4]}"
      rest="${rest#*"${match}"}"
      check_key "${shown}" "${n}" "${key}"
    done
    rest="${line}"
    while [[ "${rest}" =~ ${eq_re} ]]; do
      match="${BASH_REMATCH[0]}"
      key="${BASH_REMATCH[2]}"
      rest="${rest#*"${match}"}"
      check_key "${shown}" "${n}" "${key}"
    done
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
    find "${dir}" -type f \( -name '*.yml' -o -name '*.yaml' -o -name '*.json' -o -name '*.ini' -o ! -name '*.*' \) \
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
