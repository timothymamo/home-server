#!/usr/bin/env bash
# Tests for dev/check-home-values.sh (issue #121): the pre-cut-over check that the home inventory's main.yml
# and decrypted secrets.sops.yaml together set every required value of this repository's roles, stacks and
# cut-over checklist, and report only key names, never values. The real run (no options, decrypting sops) is
# never used here: every case runs the script's test-only interface
# `--main <file> --secrets-plain <file> [--root <dir>]` on scratch copies in a mktemp -d directory, never
# committed and never a secret. The fixtures under fixtures/check-home-values/ hold made-up values only, and
# the OK pair is kept complete for THIS repository's real roles and stacks: when a role or a stack gains a
# requirement the OK pair lacks, the `ok` case below fails; add the value to the fixture then.
#
# Usage: .github/scripts/tests/check-home-values-test.sh
# Prints one line per case (PASS <name> or FAIL <name>: <why>) and exits non-zero when any case fails.
set -euo pipefail
export LC_ALL=C

test_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${test_dir}/../../.." && pwd)"
script="${repo_root}/dev/check-home-values.sh"
fixtures="${test_dir}/fixtures/check-home-values"
base_main="${fixtures}/main.yml"
base_secrets="${fixtures}/secrets-plain.yml"
work="$(mktemp -d)"
# Remove the scratch folder however the script ends; a signal exits through the EXIT trap too.
trap 'rm -rf -- "${work}"' EXIT
trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM

passed=0
failed=0

last_rc=0
last_stdout=''
last_stderr=''
last_changed=0

record() {
  local name="$1" ok="$2" detail="${3-}"
  detail="${detail//$'\n'/ | }"
  if [ "${ok}" = 1 ]; then
    printf 'PASS %s\n' "${name}"
    passed=$((passed + 1))
  else
    printf 'FAIL %s%s\n' "${name}" "${detail:+: ${detail}}"
    failed=$((failed + 1))
  fi
}

copy_base() {
  local case_dir="$1"
  mkdir -p "${case_dir}"
  cp "${base_main}" "${case_dir}/main.yml"
  cp "${base_secrets}" "${case_dir}/secrets-plain.yml"
}

make_scratch_root() {
  local case_dir="$1"
  cp -R "${repo_root}/roles" "${repo_root}/stacks" "${repo_root}/playbooks" "${case_dir}/"
}

# Each mutating helper refuses to touch the fixture when its awk edits nothing, so a case can never become
# vacuous because a helper silently stopped matching the fixture.
helper_nothing_removed() {
  printf 'test helper %s: nothing removed (%s)\n' "$1" "$2" >&2
  exit 1
}

# The lines after a top-level key in our block-style fixtures, from the key line until the next line that starts
# in column 0 (another top-level key or a comment).
extract_top_key() {
  local file="$1" key="$2"
  if ! awk -v key="${key}" '
    BEGIN { found = 0 }
    /^[^[:space:]]/ {
      inside = ($0 ~ ("^" key ":"))
      if (inside) found = 1
    }
    inside { print }
    END { if (!found) exit 1 }
  ' "${file}"; then
    helper_nothing_removed extract_top_key "key=${key} in ${file}"
  fi
}

# Removes a top-level key and everything indented under it from a fixture. The fixtures have no blank line inside
# a top-level block.
drop_top_key() {
  local file="$1" key="$2"
  if ! awk -v key="${key}" '
    BEGIN { removed = 0 }
    skip && /^[^[:space:]]/ { skip = 0 }
    !skip && $0 ~ ("^" key ":") { skip = 1; removed = 1; next }
    !skip { print }
    END { if (!removed) exit 1 }
  ' "${file}" > "${file}.tmp"; then
    helper_nothing_removed drop_top_key "key=${key} in ${file}"
  fi
  mv "${file}.tmp" "${file}"
}

# Replaces a top-level key's block with an empty list, as an unset cut-over list value.
set_empty_list() {
  local file="$1" key="$2"
  awk -v key="${key}" '
    skip && /^[^[:space:]]/ { skip = 0 }
    !skip && $0 ~ ("^" key ":") { print key ": []"; skip = 1; next }
    !skip { print }
  ' "${file}" > "${file}.tmp"
  mv "${file}.tmp" "${file}"
}

replace_top_scalar() {
  local file="$1" key="$2" value="$3"
  awk -v key="${key}" -v value="${value}" '
    $0 ~ ("^" key ":") { print key ": " value; next }
    { print }
  ' "${file}" > "${file}.tmp"
  mv "${file}.tmp" "${file}"
}

# Replaces a top-level key's block with a block sequence of the given space-separated items.
set_top_list_items() {
  local file="$1" key="$2" items="$3"
  awk -v key="${key}" -v items="${items}" '
    skip && /^[^[:space:]]/ { skip = 0 }
    !skip && $0 ~ ("^" key ":") {
      print key ":"
      n = split(items, item, " ")
      for (i = 1; i <= n; i++) print "  - " item[i]
      skip = 1
      next
    }
    !skip { print }
  ' "${file}" > "${file}.tmp"
  mv "${file}.tmp" "${file}"
}

# Adds a secret-file entry under compose_stacks_secret_files.<stack> as root:root with the given content and mode.
add_secret_entry() {
  local file="$1" stack="$2" secret="$3" content="$4" mode="$5"
  awk -v stack="${stack}" -v secret="${secret}" -v content="${content}" -v mode="${mode}" '
    function entry() {
      print "    - name: " secret
      print "      content: " content
      print "      owner: root"
      print "      group: root"
      print "      mode: \"" mode "\""
    }
    /^compose_stacks_secret_files:[[:space:]]*$/ { in_files = 1; print; next }
    in_files && /^  [^[:space:]]/ {
      if (in_stack && !inserted) { entry(); inserted = 1 }
      in_stack = ($0 ~ ("^  " stack ":[[:space:]]*$"))
      print; next
    }
    in_files && /^[^[:space:]]/ {
      if (in_stack && !inserted) { entry(); inserted = 1 }
      in_files = 0; in_stack = 0
    }
    { print }
    END {
      if (in_stack && !inserted) { entry(); inserted = 1 }
      if (!inserted) exit 1
    }
  ' "${file}" > "${file}.tmp"
  mv "${file}.tmp" "${file}"
}

# Adds a new stack key under compose_stacks_secret_files with one secret-file entry missing its mode, so the
# check reports the stack key (as a fixed word unless it is a stacks/* directory) and the missing field.
add_secret_stack_missing_mode() {
  local file="$1" stack="$2" secret="$3" content="$4"
  if ! awk -v stack="${stack}" -v secret="${secret}" -v content="${content}" '
    BEGIN { inserted = 0; q = sprintf("%c", 34) }
    /^compose_stacks_secret_files:[[:space:]]*$/ { in_files = 1; print; next }
    in_files && /^[^[:space:]]/ {
      print "  " q stack q ":"
      print "    - name: " secret
      print "      content: " q content q
      print "      owner: root"
      print "      group: root"
      inserted = 1
      in_files = 0
    }
    { print }
    END {
      if (in_files) {
        print "  " q stack q ":"
        print "    - name: " secret
        print "      content: " q content q
        print "      owner: root"
        print "      group: root"
        inserted = 1
      }
      if (!inserted) exit 1
    }
  ' "${file}" > "${file}.tmp"; then
    helper_nothing_removed add_secret_stack_missing_mode "${stack} in ${file}"
  fi
  mv "${file}.tmp" "${file}"
}

# Removes one scalar from compose_stacks_env.<stack> in secrets-plain.yml.
drop_env_key() {
  local file="$1" stack="$2" key="$3"
  if ! awk -v stack="${stack}" -v key="${key}" '
    BEGIN { removed = 0 }
    /^compose_stacks_env:[[:space:]]*$/ { in_env = 1; print; next }
    in_env && /^[^[:space:]]/ { in_env = 0; in_stack = 0 }
    in_env && !in_stack && $0 ~ ("^  " stack ":[[:space:]]*$") { in_stack = 1; print; next }
    in_stack && /^  [^[:space:]]/ { in_stack = 0 }
    in_stack && $0 ~ ("^    " key ":") { removed = 1; next }
    { print }
    END { if (!removed) exit 1 }
  ' "${file}" > "${file}.tmp"; then
    helper_nothing_removed drop_env_key "${stack}.${key} in ${file}"
  fi
  mv "${file}.tmp" "${file}"
}

replace_env_scalar() {
  local file="$1" stack="$2" key="$3" value="$4"
  awk -v stack="${stack}" -v key="${key}" -v value="${value}" '
    /^compose_stacks_env:[[:space:]]*$/ { in_env = 1; print; next }
    in_env && /^[^[:space:]]/ { in_env = 0; in_stack = 0 }
    in_env && !in_stack && $0 ~ ("^  " stack ":[[:space:]]*$") { in_stack = 1; print; next }
    in_stack && /^  [^[:space:]]/ { in_stack = 0 }
    in_stack && $0 ~ ("^    " key ":") { print "    " key ": " value; next }
    { print }
  ' "${file}" > "${file}.tmp"
  mv "${file}.tmp" "${file}"
}

# Removes one secret-file entry (name and its content/owner/group/mode) under compose_stacks_secret_files.<stack>.
drop_secret_entry() {
  local file="$1" stack="$2" secret="$3"
  if ! awk -v stack="${stack}" -v secret="${secret}" '
    BEGIN { removed = 0 }
    /^compose_stacks_secret_files:[[:space:]]*$/ { in_files = 1; print; next }
    in_files && /^[^[:space:]]/ { in_files = 0; in_stack = 0; skipping = 0; print; next }
    in_files && /^  [^[:space:]]/ {
      if (skipping) skipping = 0
      in_stack = ($0 ~ ("^  " stack ":[[:space:]]*$"))
      print; next
    }
    in_stack && /^    - / {
      if (skipping) skipping = 0
      if ($0 ~ ("^    - name:[[:space:]]*" secret "[[:space:]]*$")) {
        skipping = 1; removed = 1; next
      }
    }
    { if (!skipping) print }
    END { if (!removed) exit 1 }
  ' "${file}" > "${file}.tmp"; then
    helper_nothing_removed drop_secret_entry "${stack}.${secret} in ${file}"
  fi
  mv "${file}.tmp" "${file}"
}

# Removes one field (e.g. mode or content) from one secret-file entry under
# compose_stacks_secret_files.<stack>.
drop_secret_field() {
  local file="$1" stack="$2" secret="$3" field="$4"
  if ! awk -v stack="${stack}" -v secret="${secret}" -v field="${field}" '
    BEGIN { removed = 0 }
    /^compose_stacks_secret_files:[[:space:]]*$/ { in_files = 1; print; next }
    in_files && /^[^[:space:]]/ { in_files = 0; in_stack = 0; in_entry = 0; print; next }
    in_files && /^  [^[:space:]]/ {
      in_stack = ($0 ~ ("^  " stack ":[[:space:]]*$"))
      in_entry = 0
      print; next
    }
    in_stack && /^    - / {
      in_entry = ($0 ~ ("^    - name:[[:space:]]*" secret "[[:space:]]*$"))
      print; next
    }
    in_stack && in_entry && $0 ~ ("^      " field ":") { removed = 1; next }
    { print }
    END { if (!removed) exit 1 }
  ' "${file}" > "${file}.tmp"; then
    helper_nothing_removed drop_secret_field "${stack}.${secret}.${field} in ${file}"
  fi
  mv "${file}.tmp" "${file}"
}

# Replaces one field (e.g. mode or owner) of one secret-file entry under compose_stacks_secret_files.<stack>.
replace_secret_field() {
  local file="$1" stack="$2" secret="$3" field="$4" value="$5"
  if ! awk -v stack="${stack}" -v secret="${secret}" -v field="${field}" -v value="${value}" '
    BEGIN { replaced = 0; q = sprintf("%c", 34) }
    /^compose_stacks_secret_files:[[:space:]]*$/ { in_files = 1; print; next }
    in_files && /^[^[:space:]]/ { in_files = 0; in_stack = 0; in_entry = 0; print; next }
    in_files && /^  [^[:space:]]/ {
      in_stack = ($0 ~ ("^  " stack ":[[:space:]]*$"))
      in_entry = 0
      print; next
    }
    in_stack && /^    - / {
      in_entry = ($0 ~ ("^    - name:[[:space:]]*" secret "[[:space:]]*$"))
      print; next
    }
    in_stack && in_entry && $0 ~ ("^      " field ":") {
      print "      " field ": " q value q
      replaced = 1
      next
    }
    { print }
    END { if (!replaced) exit 1 }
  ' "${file}" > "${file}.tmp"; then
    helper_nothing_removed replace_secret_field "${stack}.${secret}.${field} in ${file}"
  fi
  mv "${file}.tmp" "${file}"
}

# Prints the 0-based position of the secret-file entry named $3 in compose_stacks_secret_files.$2 of $1.
secret_entry_index() {
  local file="$1" stack="$2" secret="$3" index
  index="$(awk -v stack="${stack}" -v secret="${secret}" '
    BEGIN { in_stack = 0; n = 0; found = 0 }
    in_stack && $0 ~ ("^    - name:[[:space:]]*" secret "[[:space:]]*$") {
      print n; found = 1; exit 0
    }
    in_stack && /^    - / { n++ }
    $0 ~ ("^  " stack ":[[:space:]]*$") { in_stack = 1; next }
    /^  [^[:space:]]/ { in_stack = 0 }
    END { if (!found) exit 1 }
  ' "${file}")" || helper_nothing_removed secret_entry_index "${stack}.${secret} in ${file}"
  printf '%s\n' "${index}"
}

# Replaces the name of one secret-file entry under compose_stacks_secret_files.<stack>.
replace_secret_name() {
  local file="$1" stack="$2" secret="$3" value="$4"
  if ! awk -v stack="${stack}" -v secret="${secret}" -v value="${value}" '
    BEGIN { in_stack = 0; replaced = 0; q = sprintf("%c", 34) }
    in_stack && $0 ~ ("^    - name:[[:space:]]*" secret "[[:space:]]*$") {
      print "    - name: " q value q; replaced = 1; next
    }
    $0 ~ ("^  " stack ":[[:space:]]*$") { in_stack = 1; print; next }
    /^  [^[:space:]]/ { in_stack = 0 }
    { print }
    END { if (!replaced) exit 1 }
  ' "${file}" > "${file}.tmp"; then
    helper_nothing_removed replace_secret_name "${stack}.${secret} in ${file}"
  fi
  mv "${file}.tmp" "${file}"
}

# Moves a top-level key (scalar or block) from one file to the end of the other.
move_top_key() {
  local from="$1" to="$2" key="$3"
  printf '\n' >> "${to}"
  extract_top_key "${from}" "${key}" >> "${to}"
  drop_top_key "${from}" "${key}"
}

# Every leaf scalar of a fixture, skipping `name` fields: a secret file's name is an identifier the check must
# print in a missing path, and the fixtures avoid other values that are substrings of key names.
extract_values() {
  local file="$1"
  awk '
    /^[[:space:]]*#/ { next }
    /^[[:space:]]*$/ { next }
    {
      line = $0
      sub(/\r$/, "", line)
      key = ""
      val = ""
      if (line ~ /^[[:space:]]*-[[:space:]]+[^:]+:/) {
        sub(/^[[:space:]]*-[[:space:]]+/, "", line)
        split_at = index(line, ":")
        key = substr(line, 1, split_at - 1)
        val = substr(line, split_at + 1)
      } else if (line ~ /^[[:space:]]*-[[:space:]]+/) {
        sub(/^[[:space:]]*-[[:space:]]+/, "", line)
        val = line
      } else if (line ~ /^[[:space:]]*[^:]+:/) {
        split_at = index(line, ":")
        key = substr(line, 1, split_at - 1)
        val = substr(line, split_at + 1)
      } else {
        next
      }
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", val)
      if (length(val) >= 2) {
        first = substr(val, 1, 1)
        last = substr(val, length(val), 1)
        if ((first == "\"" && last == "\"") || (first == squote && last == squote)) {
          val = substr(val, 2, length(val) - 2)
        }
      }
      if (key == "name") next
      if (val == "" || val == "[]" || val == "{}") next
      print val
    }
  ' squote="'" "${file}"
}

check_no_leaks() {
  local main_file="$1" secrets_file="$2" stdout_text="$3" stderr_text="$4"
  local combined value
  combined="${stdout_text}
${stderr_text}"
  while IFS= read -r value; do
    [ -n "${value}" ] || continue
    if printf '%s\n' "${combined}" | grep -F -- "${value}" >/dev/null; then
      return 1
    fi
  done < <(extract_values "${main_file}"; extract_values "${secrets_file}")
  return 0
}

snapshot_tree() {
  find "$1" -type f -exec cksum {} + | sort
}

run_in_dir() {
  local name="$1" case_dir="$2" cwd="$3"
  shift 3
  local out_file="${work}/${name}.out"
  local err_file="${work}/${name}.err"
  local before after repo_before repo_after
  before="$(snapshot_tree "${case_dir}")"
  repo_before="$(git -C "${repo_root}" status --porcelain)"
  if ( cd "${cwd}" && bash "${script}" "$@" >"${out_file}" 2>"${err_file}" ); then
    last_rc=0
  else
    last_rc=$?
  fi
  repo_after="$(git -C "${repo_root}" status --porcelain)"
  after="$(snapshot_tree "${case_dir}")"
  last_stdout="$(cat "${out_file}")"
  last_stderr="$(cat "${err_file}")"
  last_changed=0
  if [ "${before}" != "${after}" ] || [ "${repo_before}" != "${repo_after}" ]; then
    last_changed=1
  fi
}

run_raw() {
  local name="$1" case_dir="$2"
  shift 2
  run_in_dir "${name}" "${case_dir}" "${PWD}" "$@"
}

run_normal() {
  local name="$1" case_dir="$2" main_file="$3" secrets_file="$4" root="${5-}"
  if [ -n "${root}" ]; then
    run_raw "${name}" "${case_dir}" --main "${main_file}" --secrets-plain "${secrets_file}" --root "${root}"
  else
    run_raw "${name}" "${case_dir}" --main "${main_file}" --secrets-plain "${secrets_file}"
  fi
}

expect_success() {
  local name="$1" main_file="$2" secrets_file="$3" expected="$4"
  local ok=1 detail=""
  if [ "${last_rc}" -ne 0 ]; then
    ok=0
    detail="expected exit 0, got ${last_rc}: ${last_stdout} ${last_stderr}"
  elif [ "${last_stdout}" != "${expected}" ]; then
    ok=0
    detail="expected stdout '${expected}', got '${last_stdout}'"
  elif [ "${last_changed}" -ne 0 ]; then
    ok=0
    detail="the run changed the scratch dir or the repository status"
  elif ! check_no_leaks "${main_file}" "${secrets_file}" "${last_stdout}" "${last_stderr}"; then
    ok=0
    detail="stdout or stderr leaked a fixture value"
  fi
  record "${name}" "${ok}" "${detail}"
}

expect_failure() {
  local name="$1" main_file="$2" secrets_file="$3" expected="$4"
  local ok=1 detail=""
  if [ "${last_rc}" -ne 1 ]; then
    ok=0
    detail="expected exit 1, got ${last_rc}: ${last_stdout} ${last_stderr}"
  elif [ "${last_stdout}" != "${expected}" ]; then
    ok=0
    detail="expected stdout '${expected}', got '${last_stdout}'"
  elif [ "${last_changed}" -ne 0 ]; then
    ok=0
    detail="the run changed the scratch dir or the repository status"
  elif ! check_no_leaks "${main_file}" "${secrets_file}" "${last_stdout}" "${last_stderr}"; then
    ok=0
    detail="stdout or stderr leaked a fixture value"
  fi
  record "${name}" "${ok}" "${detail}"
}

# Like expect_failure, but asserts the expected line is among stdout's lines instead of stdout being exactly
# that line: a malformed secret-file entry can legitimately trigger more than one finding. When a fifth argument
# is given, it must appear in neither stream; check_no_leaks skips name fields, so a bad entry name needs this.
expect_failure_line() {
  local name="$1" main_file="$2" secrets_file="$3" expected_line="$4" forbidden="${5-}"
  local ok=1 detail="" combined
  combined="${last_stdout}
${last_stderr}"
  if [ "${last_rc}" -ne 1 ]; then
    ok=0
    detail="expected exit 1, got ${last_rc}: ${last_stdout} ${last_stderr}"
  elif ! grep -Fqx -- "${expected_line}" <<<"${last_stdout}"; then
    ok=0
    detail="expected stdout to contain the line '${expected_line}', got '${last_stdout}'"
  elif [ -n "${forbidden}" ] && grep -F -- "${forbidden}" <<<"${combined}" >/dev/null; then
    ok=0
    detail="stdout or stderr leaked the forbidden value"
  elif [ "${last_changed}" -ne 0 ]; then
    ok=0
    detail="the run changed the scratch dir or the repository status"
  elif ! check_no_leaks "${main_file}" "${secrets_file}" "${last_stdout}" "${last_stderr}"; then
    ok=0
    detail="stdout or stderr leaked a fixture value"
  fi
  record "${name}" "${ok}" "${detail}"
}

# A rule violation: a non-zero exit, a line anchored on 'rule: ' that names every key given, without leaking
# any fixture value, and no change to the scratch dir or repository.
expect_rule_failure() {
  local name="$1" main_file="$2" secrets_file="$3"
  shift 3
  local ok=1 detail="" combined key key_re rule_lines
  combined="${last_stdout}
${last_stderr}"
  rule_lines="$(printf '%s\n' "${combined}" | grep -E '^rule: ' || true)"
  if [ "${last_rc}" -eq 0 ]; then
    ok=0
    detail="expected a non-zero exit, got 0: ${combined}"
  elif [ "${last_changed}" -ne 0 ]; then
    ok=0
    detail="the run changed the scratch dir or the repository status"
  elif [ -z "${rule_lines}" ]; then
    ok=0
    detail="expected a line starting 'rule: ', got '${combined}'"
  else
    for key in "$@"; do
      key_re="${key//./\\.}"
      # The key must end at a boundary before the next token: ', ' (another key), ' (' (the task suffix),
      # '.' (a longer dotted path: compose_stacks_secret_files.monitoring.influxdb_password is a prefix of
      # ...influxdb_password.mode), or the end of the line ($, unescaped: \$ in ERE is a literal dollar).
      if ! grep -Eq "^rule: .*${key_re}(, | \\(|\\.|$)" <<<"${rule_lines}"; then
        ok=0
        detail="expected a rule: line naming ${key}, got '${combined}'"
        break
      fi
    done
  fi
  if [ "${ok}" -eq 1 ] && ! check_no_leaks "${main_file}" "${secrets_file}" "${last_stdout}" "${last_stderr}"; then
    ok=0
    detail="stdout or stderr leaked a fixture value"
  fi
  record "${name}" "${ok}" "${detail}"
}

expect_usage() {
  local name="$1" main_file="$2" secrets_file="$3"
  local ok=1 detail=""
  if [ "${last_rc}" -ne 2 ]; then
    ok=0
    detail="expected exit 2, got ${last_rc}: ${last_stdout} ${last_stderr}"
  elif [ -n "${last_stdout}" ]; then
    ok=0
    detail="expected empty stdout, got '${last_stdout}'"
  elif [ -z "${last_stderr}" ]; then
    ok=0
    detail="expected a usage message on stderr"
  elif [ "${last_changed}" -ne 0 ]; then
    ok=0
    detail="the run changed the scratch dir or the repository status"
  elif ! check_no_leaks "${main_file}" "${secrets_file}" "${last_stdout}" "${last_stderr}"; then
    ok=0
    detail="stdout or stderr leaked a fixture value"
  fi
  record "${name}" "${ok}" "${detail}"
}

expect_repository_refusal() {
  local name="$1" main_file="$2" secrets_file="$3" needle="$4" forbidden="$5"
  local ok=1 detail="" combined
  combined="${last_stdout}
${last_stderr}"
  if [ "${last_rc}" -ne 2 ]; then
    ok=0
    detail="expected exit 2, got ${last_rc}: ${last_stdout} ${last_stderr}"
  elif [ -n "${last_stdout}" ]; then
    ok=0
    detail="expected empty stdout, got '${last_stdout}'"
  elif [ -z "${last_stderr}" ]; then
    ok=0
    detail="expected a message on stderr naming ${needle}"
  elif ! grep -Fq -- "${needle}" <<<"${last_stderr}"; then
    ok=0
    detail="expected stderr to name ${needle}, got '${last_stderr}'"
  elif grep -F -- "${forbidden}" <<<"${combined}" >/dev/null; then
    ok=0
    detail="stdout or stderr held the glob-expanded name ${forbidden}"
  elif [ "${last_changed}" -ne 0 ]; then
    ok=0
    detail="the run changed the scratch dir or the repository status"
  elif ! check_no_leaks "${main_file}" "${secrets_file}" "${last_stdout}" "${last_stderr}"; then
    ok=0
    detail="stdout or stderr leaked a fixture value"
  fi
  record "${name}" "${ok}" "${detail}"
}

# --- The complete pair passes: exactly OK, exit 0. This fails when a role or stack gains a requirement the
#     fixture lacks; add the made-up value to fixtures/check-home-values/ then. The playbook vars the fixtures
#     omit (compose_stacks_service_uid and the like) are provided by playbooks/, so a scratch root copies it. ---
case_dir="${work}/ok"
copy_base "${case_dir}"
run_normal ok "${case_dir}" "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml"
expect_success ok "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml" "OK"

# --- An asserted role variable without a default is missing. ---
case_dir="${work}/missing-role-variable"
copy_base "${case_dir}"
drop_top_key "${case_dir}/secrets-plain.yml" dotfiles_git_email
run_normal missing-role-variable "${case_dir}" "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml"
expect_failure missing-role-variable "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml" \
  "missing: dotfiles_git_email"

# --- A compose_stacks_env key a stack's compose.yaml reads is missing. ---
case_dir="${work}/missing-stack-key"
copy_base "${case_dir}"
drop_env_key "${case_dir}/secrets-plain.yml" media VPN_SERVER_CITIES
run_normal missing-stack-key "${case_dir}" "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml"
expect_failure missing-stack-key "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml" \
  "missing: compose_stacks_env.media.VPN_SERVER_CITIES"

# --- $$NAME and a commented ${NAME} in a scratch-root stack are not references the check reports. ---
case_dir="${work}/stack-references-skipped"
copy_base "${case_dir}"
make_scratch_root "${case_dir}"
mkdir -p "${case_dir}/stacks/scratch_extra"
cat > "${case_dir}/stacks/scratch_extra/compose.yaml" <<'YAML'
# ${COMMENTED_VARIABLE} is a comment, not a value the check reads.
services:
  scratch:
    image: fixture/scratch:1.0
    environment:
      LITERAL_DOLLAR: "$$NOT_A_VARIABLE"
YAML
run_normal stack-references-skipped "${case_dir}" "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml" "${case_dir}"
expect_success stack-references-skipped "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml" "OK"

# --- A secret file a stack's compose.yaml lists is missing from compose_stacks_secret_files. ---
case_dir="${work}/missing-secret-file"
copy_base "${case_dir}"
drop_secret_entry "${case_dir}/secrets-plain.yml" monitoring speedtest_app_key
run_normal missing-secret-file "${case_dir}" "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml"
expect_failure missing-secret-file "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml" \
  "missing: compose_stacks_secret_files.monitoring.speedtest_app_key"

# --- A compose_stacks_secret_files entry needs its content, owner, group and mode, reported by the entry's name. ---
while IFS='|' read -r name stack secret field; do
  [ -n "${name}" ] || continue
  case_dir="${work}/${name}"
  copy_base "${case_dir}"
  drop_secret_field "${case_dir}/secrets-plain.yml" "${stack}" "${secret}" "${field}"
  run_normal "${name}" "${case_dir}" "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml"
  expect_failure "${name}" "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml" \
    "missing: compose_stacks_secret_files.${stack}.${secret}.${field}"
done <<'CASES'
secret-file-entry-missing-mode|monitoring|influxdb_password|mode
secret-file-entry-missing-content|monitoring|influxdb_password|content
CASES

# --- A secret-file entry with an invalid name is reported by its list index, never by its name: the name is a
#     value read from the (decrypted) file and could hold a secret. Other lines may also appear (the entry has
#     no valid name, so `missing: compose_stacks_secret_files.monitoring.influxdb_password` is also reported),
#     so assert the line is present among the output lines rather than stdout being exactly one line. ---
case_dir="${work}/secret-file-entry-bad-name-missing-field"
copy_base "${case_dir}"
bad_name='madeup secret value 9f3a!'
entry_index="$(secret_entry_index "${case_dir}/secrets-plain.yml" monitoring influxdb_password)"
drop_secret_field "${case_dir}/secrets-plain.yml" monitoring influxdb_password mode
replace_secret_name "${case_dir}/secrets-plain.yml" monitoring influxdb_password "${bad_name}"
run_normal secret-file-entry-bad-name-missing-field "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_failure_line secret-file-entry-bad-name-missing-field "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" \
  "missing: compose_stacks_secret_files.monitoring.${entry_index}.mode" "${bad_name}"

# --- A secret-file entry whose name fits the valid-name rule but is not one of the stack's declared compose
#     secrets is still reported by its list index, never by its name: a secret pasted into `name:` can consist
#     of letters, digits, `_`, `.` and `-` and pass the name rule. Assert the line is present among the output
#     lines (other lines may appear), and assert the entry name appears in neither stream. ---
case_dir="${work}/secret-file-entry-undeclared-name-missing-field"
copy_base "${case_dir}"
undeclared_name='madeupToken9f3aXq7'
entry_index="$(secret_entry_index "${case_dir}/secrets-plain.yml" monitoring influxdb_password)"
drop_secret_field "${case_dir}/secrets-plain.yml" monitoring influxdb_password mode
replace_secret_name "${case_dir}/secrets-plain.yml" monitoring influxdb_password "${undeclared_name}"
run_normal secret-file-entry-undeclared-name-missing-field "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_failure_line secret-file-entry-undeclared-name-missing-field "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" \
  "missing: compose_stacks_secret_files.monitoring.${entry_index}.mode" "${undeclared_name}"

# --- Issue #123 (PR #126 follow-up) and the compose_stacks role's compose_stacks_name_pattern
#     (^[a-z0-9][a-z0-9_-]*): a compose_stacks_secret_files stack key is reported by name only when it matches the
#     pattern and is an existing stacks/<stack>/ directory; a key with other characters (command substitution, a
#     path, uppercase, a leading underscore) or a valid-looking future stack that no stacks/ folder uses is
#     reported as the fixed word <unknown stack>, and the raw key is never echoed. A valid name with a digit and
#     a hyphen whose stacks/<stack>/ folder exists is reported as is. The folder column builds a scratch root
#     with stacks/<stack>/ for the cases that pin the pattern against an existing directory. ---
while IFS='|' read -r name stack forbidden folder expected; do
  [ -n "${name}" ] || continue
  case_dir="${work}/${name}"
  copy_base "${case_dir}"
  add_secret_stack_missing_mode "${case_dir}/secrets-plain.yml" "${stack}" future_secret \
    "madeup-future-secret-9f3a"
  if [ "${folder}" = scratch ]; then
    make_scratch_root "${case_dir}"
    mkdir -p "${case_dir}/stacks/${stack}"
    run_normal "${name}" "${case_dir}" "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml" "${case_dir}"
  else
    run_normal "${name}" "${case_dir}" "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml"
  fi
  expect_failure_line "${name}" "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml" \
    "${expected}" "${forbidden}"
done <<'CASES'
secret-file-unknown-stack-cmd-substitution|evil$(x)|evil$(x)||missing: compose_stacks_secret_files.<unknown stack>.0.mode
secret-file-unknown-stack-parent-path|../x|../x||missing: compose_stacks_secret_files.<unknown stack>.0.mode
secret-file-unknown-stack-uppercase|Proxy|Proxy||missing: compose_stacks_secret_files.<unknown stack>.0.mode
secret-file-unknown-stack-not-a-directory|future_stack|future_stack||missing: compose_stacks_secret_files.<unknown stack>.0.mode
secret-file-unknown-stack-leading-underscore|_leading|_leading|scratch|missing: compose_stacks_secret_files.<unknown stack>.0.mode
secret-file-stack-name-with-hyphen-and-digit|stack-2||scratch|missing: compose_stacks_secret_files.stack-2.0.mode
CASES

# --- compose_stacks_secret_file_groups.<stack> is required when the role reads it for a stack's secret group. ---
case_dir="${work}/missing-secret-file-groups-monitoring"
copy_base "${case_dir}"
drop_top_key "${case_dir}/secrets-plain.yml" compose_stacks_secret_file_groups
run_normal missing-secret-file-groups-monitoring "${case_dir}" "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml"
expect_failure missing-secret-file-groups-monitoring "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml" \
  "missing: compose_stacks_secret_file_groups.monitoring"

# --- A malformed stack secret name is refused as a repository problem (exit 2), never glob-expanded against the
#     caller's directory. ---
case_dir="${work}/malformed-stack-secret-name"
copy_base "${case_dir}"
make_scratch_root "${case_dir}"
mkdir -p "${case_dir}/stacks/scratch_glob" "${case_dir}/cwd"
cat > "${case_dir}/stacks/scratch_glob/compose.yaml" <<'YAML'
services:
  scratch:
    image: fixture/scratch:1.0
secrets:
  "bad*name":
    file: ./fixture-secret
YAML
printf '%s\n' 'glob match fixture' > "${case_dir}/cwd/badXname"
run_in_dir malformed-stack-secret-name "${case_dir}" "${case_dir}/cwd" \
  --main "${case_dir}/main.yml" --secrets-plain "${case_dir}/secrets-plain.yml" --root "${case_dir}"
expect_repository_refusal malformed-stack-secret-name "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" scratch_glob badXname

# --- A cut-over list must be set and non-empty. ---
while IFS='|' read -r name key; do
  [ -n "${name}" ] || continue
  case_dir="${work}/${name}"
  copy_base "${case_dir}"
  set_empty_list "${case_dir}/main.yml" "${key}"
  run_normal "${name}" "${case_dir}" "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml"
  expect_failure "${name}" "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml" "missing: ${key}"
done <<'CASES'
cutover-empty-executables|backup_restore_executables
cutover-empty-ownership-exceptions|backup_restore_ownership_exceptions
CASES

# --- Cut-over scalar values a role default would otherwise let pass must be set. ---
while IFS='|' read -r name file key; do
  [ -n "${name}" ] || continue
  case_dir="${work}/${name}"
  copy_base "${case_dir}"
  if [ "${file}" = main ]; then
    drop_top_key "${case_dir}/main.yml" "${key}"
  else
    drop_top_key "${case_dir}/secrets-plain.yml" "${key}"
  fi
  run_normal "${name}" "${case_dir}" "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml"
  expect_failure "${name}" "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml" "missing: ${key}"
done <<'CASES'
cutover-missing-users-service-uid|main|users_service_uid
cutover-missing-users-service-gid|main|users_service_gid
cutover-missing-users-appdata-gid|main|users_appdata_gid
cutover-missing-backup-destination|secrets|backup_destination
cutover-missing-media-net-subnet|secrets|compose_stacks_media_net_subnet
cutover-missing-proxy-net-subnet|secrets|compose_stacks_proxy_net_subnet
cutover-missing-proxy-net-ip-range|secrets|compose_stacks_proxy_net_ip_range
CASES

# --- Cut-over stack env values must be set. ---
while IFS='|' read -r name stack key; do
  [ -n "${name}" ] || continue
  case_dir="${work}/${name}"
  copy_base "${case_dir}"
  drop_env_key "${case_dir}/secrets-plain.yml" "${stack}" "${key}"
  run_normal "${name}" "${case_dir}" "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml"
  expect_failure "${name}" "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml" \
    "missing: compose_stacks_env.${stack}.${key}"
done <<'CASES'
cutover-missing-ha-serial-device|home_automation|HA_SERIAL_DEVICE
cutover-missing-media-root|media|MEDIA_ROOT
cutover-missing-host-lan-addresses|proxy|HOST_LAN_ADDRESSES
cutover-missing-traefik-wg-address-v4|proxy|TRAEFIK_WG_ADDRESS_V4
cutover-missing-traefik-wg-address-v6|proxy|TRAEFIK_WG_ADDRESS_V6
CASES

# --- A secret-named key at any depth in main.yml is misplaced, reported by its dotted path. ---
case_dir="${work}/misplaced-nested-secret-key"
copy_base "${case_dir}"
cat >> "${case_dir}/main.yml" <<'YAML'
fixture_extra:
  nested_api_key: madeup-nested-api-key-9f3a
YAML
run_normal misplaced-nested-secret-key "${case_dir}" "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml"
expect_failure misplaced-nested-secret-key "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml" \
  "misplaced: fixture_extra.nested_api_key"

# --- A secret-named or real-data key in main.yml is misplaced: it belongs in the secrets file. ---
while IFS='|' read -r name key; do
  [ -n "${name}" ] || continue
  case_dir="${work}/${name}"
  copy_base "${case_dir}"
  move_top_key "${case_dir}/secrets-plain.yml" "${case_dir}/main.yml" "${key}"
  run_normal "${name}" "${case_dir}" "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml"
  expect_failure "${name}" "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml" "misplaced: ${key}"
done <<'CASES'
misplaced-secret-key|mounts_smb_password
misplaced-compose-stacks-env|compose_stacks_env
misplaced-compose-stacks-secret-files|compose_stacks_secret_files
CASES

# --- A top-level key set in both files is a duplicate. ---
case_dir="${work}/duplicate-top-level-key"
copy_base "${case_dir}"
printf '%s\n' 'pull_repo_url: https://duplicate.homeserver.test/repo.git' >> "${case_dir}/secrets-plain.yml"
run_normal duplicate-top-level-key "${case_dir}" "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml"
expect_failure duplicate-top-level-key "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml" \
  "duplicate: pull_repo_url"

# --- Every placeholder value anywhere in either file is reported by its dotted key path. ---
while IFS='|' read -r name file stack key value expected; do
  [ -n "${name}" ] || continue
  case_dir="${work}/${name}"
  copy_base "${case_dir}"
  if [ "${file}" = main ]; then
    target="${case_dir}/main.yml"
  else
    target="${case_dir}/secrets-plain.yml"
  fi
  if [ "${stack}" = - ]; then
    replace_top_scalar "${target}" "${key}" "${value}"
  else
    replace_env_scalar "${target}" "${stack}" "${key}" "${value}"
  fi
  run_normal "${name}" "${case_dir}" "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml"
  expect_failure "${name}" "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml" "${expected}"
done <<'CASES'
placeholder-changeme|main|-|packages_timezone|changeme-zone|placeholder: packages_timezone
placeholder-CHANGEME|secrets|-|dotfiles_git_name|CHANGEME-Operator|placeholder: dotfiles_git_name
placeholder-example-com|main|-|pull_repo_url|https://example.com/example/home-server.git|placeholder: pull_repo_url
placeholder-192-0-2|secrets|proxy|WG_ADDRESS_V4|192.0.2.42|placeholder: compose_stacks_env.proxy.WG_ADDRESS_V4
placeholder-198-51-100|secrets|-|compose_stacks_media_net_subnet|198.51.100.0/24|placeholder: compose_stacks_media_net_subnet
placeholder-203-0-113|secrets|proxy|WG_SUBNET_V4|203.0.113.0/24|placeholder: compose_stacks_env.proxy.WG_SUBNET_V4
CASES

# --- The required role variable list follows the roles: a new assert `is defined` with no default in a scratch
#     root becomes a missing key. ---
case_dir="${work}/roles-in-sync"
copy_base "${case_dir}"
make_scratch_root "${case_dir}"
cat >> "${case_dir}/roles/pull/tasks/main.yml" <<'YAML'

- name: Require the new role variable
  ansible.builtin.assert:
    that:
      - newrole_required_x is defined
    fail_msg: pull: newrole_required_x is required
    quiet: true
YAML
run_normal roles-in-sync "${case_dir}" "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml" "${case_dir}"
expect_failure roles-in-sync "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml" "missing: newrole_required_x"

# --- Issue #145 fix 3: a variable a playbook reads that is defined only in another role's defaults is
#     required unless playbooks/group_vars/ defines it. ---
case_dir="${work}/cross-role-default-required"
copy_base "${case_dir}"
make_scratch_root "${case_dir}"
mkdir -p "${case_dir}/roles/fixture_shared/defaults"
cat > "${case_dir}/roles/fixture_shared/defaults/main.yml" <<'YAML'
---
fixture_shared_value: fixture-value
YAML
cat > "${case_dir}/playbooks/fixture_shared.yml" <<'YAML'
---
- name: Fixture play reading another role's default
  hosts: homeserver
  gather_facts: false
  vars:
    fixture_play_alias: "{{ fixture_shared_value }}"
  roles: []
YAML
run_normal cross-role-default-required "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" "${case_dir}"
expect_failure cross-role-default-required "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml" \
  "missing: fixture_shared_value"

case_dir="${work}/cross-role-group-vars-provided"
copy_base "${case_dir}"
make_scratch_root "${case_dir}"
mkdir -p "${case_dir}/roles/fixture_shared/defaults"
cat > "${case_dir}/roles/fixture_shared/defaults/main.yml" <<'YAML'
---
fixture_shared_value: fixture-value
YAML
cat > "${case_dir}/playbooks/fixture_shared.yml" <<'YAML'
---
- name: Fixture play reading another role's default
  hosts: homeserver
  gather_facts: false
  vars:
    fixture_play_alias: "{{ fixture_shared_value }}"
  roles: []
YAML
mkdir -p "${case_dir}/playbooks/group_vars"
if [ -f "${case_dir}/playbooks/group_vars/all.yml" ]; then
  printf '\nfixture_shared_value: fixture-value\n' >> "${case_dir}/playbooks/group_vars/all.yml"
else
  cat > "${case_dir}/playbooks/group_vars/all.yml" <<'YAML'
---
fixture_shared_value: fixture-value
YAML
fi
run_normal cross-role-group-vars-provided "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" "${case_dir}"
expect_success cross-role-group-vars-provided "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" "OK"

# --- Issue #157: the compose_stacks role's check of compose_stacks_enabled runs on the inventory's own list,
#     not only on every folder under stacks/: an unknown or duplicated stack fails with a rule: line naming
#     compose_stacks_enabled, never the stack names. ---
case_dir="${work}/rule-compose-stacks-enabled-unknown"
copy_base "${case_dir}"
set_top_list_items "${case_dir}/main.yml" compose_stacks_enabled "proxy hom_automation"
run_normal rule-compose-stacks-enabled-unknown "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-compose-stacks-enabled-unknown "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" compose_stacks_enabled

case_dir="${work}/rule-compose-stacks-enabled-duplicate"
copy_base "${case_dir}"
set_top_list_items "${case_dir}/main.yml" compose_stacks_enabled "proxy proxy"
run_normal rule-compose-stacks-enabled-duplicate "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-compose-stacks-enabled-duplicate "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" compose_stacks_enabled

# --- Issue #157 §2: check-home-values runs the compose_stacks role's static value-and-secret-file checks
#     that need no host (values only), fails non-zero naming the keys and never a value. ---
case_dir="${work}/rule-home-subnets-overlaps-proxy-net"
copy_base "${case_dir}"
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy HOME_SUBNETS \
  "10.99.2.0/24,10.99.3.42/32,fd00:9f3a::2a/128,10.99.16.128/25"
run_normal rule-home-subnets-overlaps-proxy-net "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-home-subnets-overlaps-proxy-net "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" HOME_SUBNETS compose_stacks_proxy_net_subnet

case_dir="${work}/rule-home-subnets-overlaps-media-net"
copy_base "${case_dir}"
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy HOME_SUBNETS \
  "10.99.2.0/24,10.99.3.42/32,fd00:9f3a::2a/128,10.99.0.128/25"
run_normal rule-home-subnets-overlaps-media-net "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-home-subnets-overlaps-media-net "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" HOME_SUBNETS compose_stacks_media_net_subnet

case_dir="${work}/rule-home-subnets-proxy-gateway"
copy_base "${case_dir}"
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy HOME_SUBNETS \
  "10.99.2.0/24,10.99.3.42/32,fd00:9f3a::2a/128,10.99.16.1/32"
run_normal rule-home-subnets-proxy-gateway "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-home-subnets-proxy-gateway "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" HOME_SUBNETS compose_stacks_proxy_net_subnet

case_dir="${work}/rule-home-subnets-whole-wg-subnet"
copy_base "${case_dir}"
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy HOME_SUBNETS \
  "10.99.2.0/24,10.99.3.0/24,10.99.3.42/32,fd00:9f3a::2a/128"
run_normal rule-home-subnets-whole-wg-subnet "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-home-subnets-whole-wg-subnet "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" HOME_SUBNETS WG_SUBNET_V4

case_dir="${work}/rule-home-subnets-missing-wg-address-v4"
copy_base "${case_dir}"
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy HOME_SUBNETS \
  "10.99.2.0/24,fd00:9f3a::2a/128"
run_normal rule-home-subnets-missing-wg-address-v4 "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-home-subnets-missing-wg-address-v4 "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" HOME_SUBNETS WG_ADDRESS_V4

case_dir="${work}/rule-home-subnets-docker-pool"
copy_base "${case_dir}"
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy HOME_SUBNETS \
  "10.99.2.0/24,10.99.3.42/32,fd00:9f3a::2a/128,172.20.0.0/24"
run_normal rule-home-subnets-docker-pool "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-home-subnets-docker-pool "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" HOME_SUBNETS

case_dir="${work}/rule-home-subnets-zero-prefix"
copy_base "${case_dir}"
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy HOME_SUBNETS \
  "0.0.0.0/0,10.99.2.0/24,10.99.3.42/32,fd00:9f3a::2a/128"
run_normal rule-home-subnets-zero-prefix "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-home-subnets-zero-prefix "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" HOME_SUBNETS

case_dir="${work}/rule-host-lan-addresses-cidr"
copy_base "${case_dir}"
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy HOST_LAN_ADDRESSES "10.99.8.0/24"
run_normal rule-host-lan-addresses-cidr "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-host-lan-addresses-cidr "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" HOST_LAN_ADDRESSES

case_dir="${work}/rule-host-lan-addresses-empty-entry"
copy_base "${case_dir}"
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy HOST_LAN_ADDRESSES "10.99.8.10,"
run_normal rule-host-lan-addresses-empty-entry "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-host-lan-addresses-empty-entry "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" HOST_LAN_ADDRESSES

case_dir="${work}/rule-traefik-wg-address-v4-outside"
copy_base "${case_dir}"
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy TRAEFIK_WG_ADDRESS_V4 "10.99.4.43"
run_normal rule-traefik-wg-address-v4-outside "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-traefik-wg-address-v4-outside "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" TRAEFIK_WG_ADDRESS_V4 WG_SUBNET_V4

case_dir="${work}/rule-traefik-wg-address-v4-equals-wg-address"
copy_base "${case_dir}"
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy TRAEFIK_WG_ADDRESS_V4 "10.99.3.42"
run_normal rule-traefik-wg-address-v4-equals-wg-address "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-traefik-wg-address-v4-equals-wg-address "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" TRAEFIK_WG_ADDRESS_V4 WG_ADDRESS_V4

case_dir="${work}/rule-traefik-wg-address-v6-outside"
copy_base "${case_dir}"
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy TRAEFIK_WG_ADDRESS_V6 "fd00:9f3b::2b"
run_normal rule-traefik-wg-address-v6-outside "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-traefik-wg-address-v6-outside "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" TRAEFIK_WG_ADDRESS_V6 WG_SUBNET_V6

case_dir="${work}/rule-plex-transcode-dir-outside-cache"
copy_base "${case_dir}"
replace_env_scalar "${case_dir}/secrets-plain.yml" media PLEX_TRANSCODE_DIR "/tmp/plex-transcode"
run_normal rule-plex-transcode-dir-outside-cache "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-plex-transcode-dir-outside-cache "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" PLEX_TRANSCODE_DIR

case_dir="${work}/rule-secret-file-mode"
copy_base "${case_dir}"
replace_secret_field "${case_dir}/secrets-plain.yml" monitoring influxdb_password mode "0644"
run_normal rule-secret-file-mode "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-secret-file-mode "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" compose_stacks_secret_files.monitoring.influxdb_password mode

# --- Issue #157 (auditor, low): a value with an underscore is never printed as a key. The rule failure sits on
#     a secret file entry named underscore_probe whose content is the made-up secret value (the underscore
#     value, never a key name); the message names the entry, and check_no_leaks refuses the content in either
#     stream. ---
case_dir="${work}/rule-secret-file-underscore-value"
copy_base "${case_dir}"
add_secret_entry "${case_dir}/secrets-plain.yml" monitoring underscore_probe \
  fixture_secret_value_9f3a "0644"
run_normal rule-secret-file-underscore-value "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-secret-file-underscore-value "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" compose_stacks_secret_files.monitoring.underscore_probe.mode

case_dir="${work}/rule-secret-file-owner"
copy_base "${case_dir}"
replace_secret_field "${case_dir}/secrets-plain.yml" monitoring influxdb_password owner "svc-home"
run_normal rule-secret-file-owner "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-secret-file-owner "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" compose_stacks_secret_files.monitoring.influxdb_password owner

case_dir="${work}/rule-secret-file-group"
copy_base "${case_dir}"
replace_secret_field "${case_dir}/secrets-plain.yml" monitoring influxdb_password group "472"
run_normal rule-secret-file-group "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-secret-file-group "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" compose_stacks_secret_files.monitoring.influxdb_password group

case_dir="${work}/rule-secret-file-content-whitespace"
copy_base "${case_dir}"
replace_secret_field "${case_dir}/secrets-plain.yml" monitoring influxdb_password content "   "
run_normal rule-secret-file-content-whitespace "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-secret-file-content-whitespace "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" compose_stacks_secret_files.monitoring.influxdb_password content

case_dir="${work}/rule-secret-file-groups-appdata-gid"
copy_base "${case_dir}"
drop_top_key "${case_dir}/secrets-plain.yml" compose_stacks_secret_file_groups
cat >> "${case_dir}/secrets-plain.yml" <<'YAML'
compose_stacks_secret_file_groups:
  monitoring:
    - 2001
YAML
run_normal rule-secret-file-groups-appdata-gid "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-secret-file-groups-appdata-gid "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" compose_stacks_secret_file_groups monitoring

case_dir="${work}/rule-traefik-address-outside-subnet"
copy_base "${case_dir}"
replace_top_scalar "${case_dir}/main.yml" compose_stacks_deploy true
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy TRAEFIK_PROXY_NET_ADDRESS "10.99.17.10"
run_normal rule-traefik-address-outside-subnet "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-traefik-address-outside-subnet "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" TRAEFIK_PROXY_NET_ADDRESS compose_stacks_proxy_net_subnet

case_dir="${work}/rule-traefik-address-inside-ip-range"
copy_base "${case_dir}"
replace_top_scalar "${case_dir}/main.yml" compose_stacks_deploy true
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy TRAEFIK_PROXY_NET_ADDRESS "10.99.16.10"
run_normal rule-traefik-address-inside-ip-range "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-traefik-address-inside-ip-range "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" TRAEFIK_PROXY_NET_ADDRESS compose_stacks_proxy_net_ip_range

case_dir="${work}/rule-traefik-address-network-address"
copy_base "${case_dir}"
replace_top_scalar "${case_dir}/main.yml" compose_stacks_deploy true
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy TRAEFIK_PROXY_NET_ADDRESS "10.99.16.0"
run_normal rule-traefik-address-network-address "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-traefik-address-network-address "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" TRAEFIK_PROXY_NET_ADDRESS compose_stacks_proxy_net_subnet

case_dir="${work}/rule-traefik-address-broadcast"
copy_base "${case_dir}"
replace_top_scalar "${case_dir}/main.yml" compose_stacks_deploy true
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy TRAEFIK_PROXY_NET_ADDRESS "10.99.16.255"
run_normal rule-traefik-address-broadcast "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-traefik-address-broadcast "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" TRAEFIK_PROXY_NET_ADDRESS compose_stacks_proxy_net_subnet

case_dir="${work}/rule-wg-address-v4-outside-subnet"
copy_base "${case_dir}"
replace_top_scalar "${case_dir}/main.yml" compose_stacks_deploy true
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy WG_ADDRESS_V4 "10.99.4.42"
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy HOME_SUBNETS \
  "10.99.2.0/24,10.99.4.42/32,fd00:9f3a::2a/128"
run_normal rule-wg-address-v4-outside-subnet "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-wg-address-v4-outside-subnet "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" WG_ADDRESS_V4 WG_SUBNET_V4

case_dir="${work}/rule-wg-address-v4-network-address"
copy_base "${case_dir}"
replace_top_scalar "${case_dir}/main.yml" compose_stacks_deploy true
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy WG_ADDRESS_V4 "10.99.3.0"
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy HOME_SUBNETS \
  "10.99.2.0/24,10.99.3.0/32,fd00:9f3a::2a/128"
run_normal rule-wg-address-v4-network-address "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-wg-address-v4-network-address "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" WG_ADDRESS_V4 WG_SUBNET_V4

case_dir="${work}/rule-wg-address-v6-outside-subnet"
copy_base "${case_dir}"
replace_top_scalar "${case_dir}/main.yml" compose_stacks_deploy true
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy WG_ADDRESS_V6 "fd00:9f3b::2a"
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy HOME_SUBNETS \
  "10.99.2.0/24,10.99.3.42/32,fd00:9f3b::2a/128"
run_normal rule-wg-address-v6-outside-subnet "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-wg-address-v6-outside-subnet "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" WG_ADDRESS_V6 WG_SUBNET_V6

case_dir="${work}/rule-wg-subnet-v4-host-bits"
copy_base "${case_dir}"
replace_top_scalar "${case_dir}/main.yml" compose_stacks_deploy true
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy WG_SUBNET_V4 "10.99.3.4/24"
run_normal rule-wg-subnet-v4-host-bits "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-wg-subnet-v4-host-bits "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" WG_SUBNET_V4

case_dir="${work}/rule-media-net-in-docker-pool"
copy_base "${case_dir}"
replace_top_scalar "${case_dir}/main.yml" compose_stacks_deploy true
replace_top_scalar "${case_dir}/secrets-plain.yml" compose_stacks_media_net_subnet "172.20.0.0/24"
run_normal rule-media-net-in-docker-pool "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-media-net-in-docker-pool "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" compose_stacks_media_net_subnet

case_dir="${work}/rule-media-net-overlaps-proxy-net"
copy_base "${case_dir}"
replace_top_scalar "${case_dir}/main.yml" compose_stacks_deploy true
replace_top_scalar "${case_dir}/secrets-plain.yml" compose_stacks_media_net_subnet "10.99.16.0/24"
run_normal rule-media-net-overlaps-proxy-net "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-media-net-overlaps-proxy-net "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" compose_stacks_media_net_subnet compose_stacks_proxy_net_subnet

case_dir="${work}/rule-proxy-net-in-docker-pool"
copy_base "${case_dir}"
replace_top_scalar "${case_dir}/main.yml" compose_stacks_deploy true
replace_top_scalar "${case_dir}/secrets-plain.yml" compose_stacks_proxy_net_subnet "172.20.0.0/24"
replace_top_scalar "${case_dir}/secrets-plain.yml" compose_stacks_proxy_net_ip_range "172.20.0.0/25"
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy TRAEFIK_PROXY_NET_ADDRESS "172.20.0.254"
run_normal rule-proxy-net-in-docker-pool "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-proxy-net-in-docker-pool "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" compose_stacks_proxy_net_subnet

case_dir="${work}/rule-proxy-ip-range-outside-subnet"
copy_base "${case_dir}"
replace_top_scalar "${case_dir}/main.yml" compose_stacks_deploy true
replace_top_scalar "${case_dir}/secrets-plain.yml" compose_stacks_proxy_net_ip_range "10.99.0.0/24"
run_normal rule-proxy-ip-range-outside-subnet "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-proxy-ip-range-outside-subnet "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" compose_stacks_proxy_net_ip_range compose_stacks_proxy_net_subnet

case_dir="${work}/rule-proxy-ip-range-host-bits"
copy_base "${case_dir}"
replace_top_scalar "${case_dir}/main.yml" compose_stacks_deploy true
replace_top_scalar "${case_dir}/secrets-plain.yml" compose_stacks_proxy_net_ip_range "10.99.16.1/25"
run_normal rule-proxy-ip-range-host-bits "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-proxy-ip-range-host-bits "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" compose_stacks_proxy_net_ip_range

case_dir="${work}/rule-wg-subnet-v4-overlaps-media-net"
copy_base "${case_dir}"
replace_top_scalar "${case_dir}/main.yml" compose_stacks_deploy true
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy WG_SUBNET_V4 "10.99.0.0/24"
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy WG_ADDRESS_V4 "10.99.0.42"
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy TRAEFIK_WG_ADDRESS_V4 "10.99.0.43"
replace_env_scalar "${case_dir}/secrets-plain.yml" proxy HOME_SUBNETS \
  "10.99.2.0/24,10.99.0.42/32,fd00:9f3a::2a/128"
run_normal rule-wg-subnet-v4-overlaps-media-net "${case_dir}" "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml"
expect_rule_failure rule-wg-subnet-v4-overlaps-media-net "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" WG_SUBNET_V4 compose_stacks_media_net_subnet

# --- Issue #157 (auditor, low): expect_rule_failure's end-of-line alternative matches a key at the end of a
#     rule line. Feed the helper a synthetic rule line ending in the key through the recorded run's globals;
#     with a literal '\$' in grep's ERE this failed, and the unescaped '$' accepts it. ---
case_dir="${work}/rule-key-at-end-of-line"
copy_base "${case_dir}"
last_rc=1
last_stdout='rule: HOME_SUBNETS'
last_stderr=''
last_changed=0
expect_rule_failure rule-key-at-end-of-line "${case_dir}/main.yml" \
  "${case_dir}/secrets-plain.yml" HOME_SUBNETS

# --- A cached pinned yq is re-verified on every use: a planted executable is refused with a digest mismatch,
#     never run and never replaced (curl is fake and records any download attempt). ---
case_dir="${work}/yq-cached-digest"
mkdir -p "${case_dir}/dev" "${case_dir}/bin" "${case_dir}/cwd"
cp "${repo_root}/dev/yq.sh" "${case_dir}/dev/yq.sh"
chmod 0755 "${case_dir}/dev/yq.sh"
yq_version="$(awk -F'"' '/^version="/ { print $2; exit }' "${case_dir}/dev/yq.sh")"
if [ -z "${yq_version}" ]; then
  record yq-cached-digest 0 "could not read the pinned yq version from dev/yq.sh"
else
  mkdir -p "${case_dir}/.cache/yq/${yq_version}"
  planted="${case_dir}/.cache/yq/${yq_version}/yq"
  marker="planted-cached-yq-marker-9f3a"
  cat > "${planted}" <<YQ
#!/bin/sh
echo "${marker}"
echo "${marker}" >&2
exit 0
YQ
  chmod 0755 "${planted}"
  for tool in awk bash basename cat chmod cp cut dirname grep head mkdir mktemp mv rm sed sha256sum shasum stat tail tr uname; do
    tool_path="$(command -v "${tool}" || true)"
    [ -n "${tool_path}" ] || continue
    ln -s "${tool_path}" "${case_dir}/bin/${tool}"
  done
  cat > "${case_dir}/bin/curl" <<'CURL'
#!/bin/sh
printf '%s\n' curl-called > "${0%/*}/curl-called"
exit 1
CURL
  chmod 0755 "${case_dir}/bin/curl"
  before="$(snapshot_tree "${case_dir}")"
  repo_before="$(git -C "${repo_root}" status --porcelain)"
  yq_out_file="${work}/yq-cached-digest.out"
  yq_err_file="${work}/yq-cached-digest.err"
  yq_rc=0
  if PATH="${case_dir}/bin" "$(command -v bash)" "${case_dir}/dev/yq.sh" --print-path \
    >"${yq_out_file}" 2>"${yq_err_file}"; then
    yq_rc=0
  else
    yq_rc=$?
  fi
  yq_out="$(cat "${yq_out_file}")"
  yq_err="$(cat "${yq_err_file}")"
  after="$(snapshot_tree "${case_dir}")"
  repo_after="$(git -C "${repo_root}" status --porcelain)"
  yq_lower="$(printf '%s\n' "${yq_err}" | tr '[:upper:]' '[:lower:]')"
  ok=1
  detail=""
  if [ "${yq_rc}" -eq 0 ]; then
    ok=0
    detail="expected a non-zero exit for a cached yq whose digest does not match, got 0: ${yq_out} ${yq_err}"
  elif [ -n "${yq_out}" ]; then
    ok=0
    detail="expected empty stdout, got '${yq_out}'"
  elif [ -z "${yq_err}" ]; then
    ok=0
    detail="expected a digest-mismatch message on stderr"
  elif ! grep -Eq 'sha-?256|digest' <<<"${yq_lower}"; then
    ok=0
    detail="expected stderr to mention the digest, got '${yq_err}'"
  elif ! grep -Eq 'does not match|mismatch|not match|differ' <<<"${yq_lower}"; then
    ok=0
    detail="expected stderr to report a digest mismatch, got '${yq_err}'"
  elif grep -F -- "${marker}" <<<"${yq_out}
${yq_err}" >/dev/null; then
    ok=0
    detail="the planted cached yq was run: the marker reached stdout or stderr"
  elif [ -e "${case_dir}/bin/curl-called" ]; then
    ok=0
    detail="the script tried to download a replacement yq instead of refusing"
  elif [ "${before}" != "${after}" ]; then
    ok=0
    detail="the run changed the scratch dir"
  elif [ "${repo_before}" != "${repo_after}" ]; then
    ok=0
    detail="the run changed the repository status"
  elif ! check_no_leaks "${base_main}" "${base_secrets}" "${yq_out}" "${yq_err}"; then
    ok=0
    detail="stdout or stderr leaked a fixture value"
  fi
  record yq-cached-digest "${ok}" "${detail}"
fi

# --- Usage errors exit 2, print nothing on stdout and a message on stderr. ---
case_dir="${work}/usage-unknown-option"
copy_base "${case_dir}"
run_raw usage-unknown-option "${case_dir}" --main "${case_dir}/main.yml" \
  --secrets-plain "${case_dir}/secrets-plain.yml" --bogus
expect_usage usage-unknown-option "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml"

case_dir="${work}/usage-main-alone"
copy_base "${case_dir}"
run_raw usage-main-alone "${case_dir}" --main "${case_dir}/main.yml"
expect_usage usage-main-alone "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml"

case_dir="${work}/usage-unreadable-secrets"
copy_base "${case_dir}"
run_raw usage-unreadable-secrets "${case_dir}" --main "${case_dir}/main.yml" \
  --secrets-plain "${case_dir}/no-such-secrets.yml"
expect_usage usage-unreadable-secrets "${case_dir}/main.yml" "${case_dir}/secrets-plain.yml"

printf 'check-home-values-test: %d passed, %d failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
