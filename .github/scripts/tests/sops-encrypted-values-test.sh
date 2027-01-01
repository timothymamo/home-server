#!/usr/bin/env bash
# Tests for .github/scripts/sops-encrypted-values.sh: builds fixture repositories in a scratch directory (a
# mktemp -d one, never committed) and checks every accept/refuse rule the secrets backend's encrypted-values
# check pins (prds/8-secrets-backend.md, CI acceptance criteria). No network, no key, no sops: the script reads
# the files' text alone.
#
# Usage: .github/scripts/tests/sops-encrypted-values-test.sh
# Prints one line per case (PASS <name> or FAIL <name>: <why>) and exits non-zero when any case fails.
set -euo pipefail
export LC_ALL=C GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

test_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${test_dir}/../sops-encrypted-values.sh"
work="$(mktemp -d)"
# Remove the scratch folder however the script ends; a signal exits through the EXIT trap too.
trap 'rm -rf -- "${work}"' EXIT
trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM

readonly enc='ENC[AES256_GCM,data:YWJj,iv:YWJj,tag:YWJj,type:str]'
readonly enc_comment='ENC[AES256_GCM,data:YWJj,iv:YWJj,tag:YWJj,type:comment]'
readonly age_recipient='age1aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'

# The allowlisted sops metadata block: an age recipient with its enc armour, unencrypted_suffix (sops's own
# default, which it writes into every file when .sops.yaml sets no other crypt rule), lastmodified, mac and
# version.
readonly sops_prefix=$'sops:\n    age:\n        - recipient: '"${age_recipient}"$'\n          enc: |\n            -----BEGIN AGE ENCRYPTED FILE-----\n            YWJj\n            -----END AGE ENCRYPTED FILE-----\n'
readonly sops_suffix=$'    lastmodified: "2020-01-01T00:00:00Z"\n    mac: '"${enc}"$'\n    version: 3.9.1\n'
readonly default_rule=$'    unencrypted_suffix: _unencrypted\n'
readonly metadata="${sops_prefix}${default_rule}${sops_suffix}"

passed=0
failed=0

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

run_rc=0
run_out=''
run_script() {
  local repo="$1"
  shift
  if run_out="$(cd "${repo}" && bash "${script}" "$@" 2>&1)"; then
    run_rc=0
  else
    run_rc=$?
  fi
}

seed_file() {
  local repo="$1" file="$2" content="$3"
  git init -q "${repo}"
  printf '%s' "${content}" > "${repo}/${file}"
  git -C "${repo}" add -- "${file}"
}

expect_case() {
  local name="$1" expected="$2" file="$3" content="$4"
  shift 4
  local repo="${work}/${name}"
  seed_file "${repo}" "${file}" "${content}"
  run_script "${repo}"
  if [ "${expected}" = accept ]; then
    if [ "${run_rc}" -eq 0 ]; then
      record "${name}" 1
    else
      record "${name}" 0 "expected accept, rc=${run_rc}: ${run_out}"
    fi
  elif [ "${run_rc}" -ne 0 ]; then
    local token missing=''
    for token in "$@"; do
      [[ "${run_out}" == *"${token}"* ]] || missing="${missing:+${missing}, }${token}"
    done
    if [ -n "${missing}" ]; then
      record "${name}" 0 "refused, but the output lacks: ${missing}: ${run_out}"
    else
      record "${name}" 1
    fi
  else
    record "${name}" 0 "expected reject, accepted: ${run_out}"
  fi
}

# A failing file whose name holds control bytes or :: must not be echoed verbatim, and no output line may be
# injected without the script's own prefix (a newline in the name could otherwise start a workflow command).
expect_reject_safe_name() {
  local name="$1" file="$2" content="$3"
  local repo="${work}/${name}" line ok=1 detail=''
  seed_file "${repo}" "${file}" "${content}"
  run_script "${repo}"
  if [ "${run_rc}" -eq 0 ]; then
    ok=0
    detail="expected reject, accepted: ${run_out}"
  elif [[ "${run_out}" == *"${file}"* ]]; then
    ok=0
    detail="the file name appears verbatim in the output"
  elif [[ "${run_out}" == *::* ]]; then
    ok=0
    detail="the output holds :: (a workflow command marker)"
  else
    while IFS= read -r line; do
      [ -n "${line}" ] || continue
      if [[ "${line}" != 'sops-encrypted-values: '* ]]; then
        ok=0
        detail="unprefixed output line: ${line}"
        break
      fi
    done <<<"${run_out}"
  fi
  record "${name}" "${ok}" "${detail}"
}

# --- Files the check accepts. ---
readonly well_formed_header=$'---\n#'"${enc_comment}"$'\nadmin_password: '"${enc}"$'\nnested:\n    inner: '"${enc}"$'\ndeep:\n    deeper:\n        number: ENC[AES256_GCM,data:YWJj,iv:YWJj,tag:YWJj,type:int]\nlist_of_values:\n    - '"${enc}"$'\n    - '"${enc}"$'\nempty_map: {}\nempty_list: []\n'
expect_case valid-file accept secrets.sops.yaml "${well_formed_header}${metadata}"

# --staged reads the index, not the working tree: stage a valid file, then put a plain value in the worktree.
staged_repo="${work}/staged-uses-index"
seed_file "${staged_repo}" secrets.sops.yaml "${well_formed_header}${metadata}"
printf '%s' 'db_password: changeme
' > "${staged_repo}/secrets.sops.yaml"
run_script "${staged_repo}" --staged
staged_rc="${run_rc}" staged_out="${run_out}"
run_script "${staged_repo}"
if [ "${staged_rc}" -eq 0 ] && [ "${run_rc}" -ne 0 ]; then
  record staged-uses-index 1
else
  record staged-uses-index 0 \
    "--staged rc=${staged_rc} (${staged_out}), working tree rc=${run_rc} (${run_out})"
fi

# --- A plain scalar or comment, and malformed keys: every file is otherwise well formed. ---
expect_case plain-key-looking-comment reject secrets.sops.yaml \
  $'db_password: changeme-plain #:\n'"${metadata}"
expect_case key-with-spaces reject secrets.sops.yaml \
  "bad key: ${enc}"$'\n'"${metadata}"
expect_case quoted-value-like-key reject secrets.sops.yaml \
  $'"user: changeme":\n    inner: '"${enc}"$'\n'"${metadata}"
expect_case plain-value reject secrets.sops.yaml \
  $'db_password: changeme\n'"${metadata}"
expect_case block-literal reject secrets.sops.yaml \
  $'description: |\n    a value\n'"${metadata}"
expect_case block-folded reject secrets.sops.yaml \
  $'description: >\n    a value\n'"${metadata}"
expect_case anchors-aliases-merge reject secrets.sops.yaml \
  $'base: &anchor\n    value: '"${enc}"$'\nmerged:\n    <<: *anchor\n'"${metadata}"
expect_case tag reject secrets.sops.yaml \
  "value: !!str ${enc}"$'\n'"${metadata}"
expect_case flow-mapping reject secrets.sops.yaml \
  $'data: {a: b}\n'"${metadata}"
expect_case second-document reject secrets.sops.yaml \
  "${metadata}"$'---\nother: '"${enc}"$'\n'
expect_case tab reject secrets.sops.yaml \
  $'\tkey: '"${enc}"$'\n'"${metadata}"
expect_case crlf reject secrets.sops.yaml \
  "value: ${enc}"$'\r\n'"${metadata}"
expect_case plain-comment-after-enc reject secrets.sops.yaml \
  "db_password: ${enc} # not encrypted"$'\n'"${metadata}"

# --- The sops: metadata block: only age recipient + enc armour, lastmodified, mac and version are allowed. ---
expect_case sops-extra-plain reject secrets.sops.yaml \
  $'value: '"${enc}"$'\n'"${sops_prefix}"$'    extra_plain: changeme\n'"${sops_suffix}"
expect_case sops-plain-comment reject secrets.sops.yaml \
  $'value: '"${enc}"$'\n'"${sops_prefix}"$'    # a plain comment\n'"${sops_suffix}"
expect_case sops-unencrypted-suffix reject secrets.sops.yaml \
  $'value: '"${enc}"$'\n'"${sops_prefix}"$'    unencrypted_suffix: _plain\n'"${sops_suffix}"
expect_case sops-unencrypted-regex reject secrets.sops.yaml \
  $'value: '"${enc}"$'\n'"${sops_prefix}"$'    unencrypted_regex: ^x$\n'"${sops_suffix}"
expect_case sops-encrypted-regex reject secrets.sops.yaml \
  $'value: '"${enc}"$'\n'"${sops_prefix}"$'    encrypted_regex: ^(data)$\n'"${sops_suffix}"
expect_case sops-kms reject secrets.sops.yaml \
  $'value: '"${enc}"$'\n'"${sops_prefix}"$'    kms: []\n'"${sops_suffix}"
expect_case sops-pgp reject secrets.sops.yaml \
  $'value: '"${enc}"$'\n'"${sops_prefix}"$'    pgp: []\n'"${sops_suffix}"
expect_case no-sops-block reject secrets.sops.yaml \
  $'admin_password: '"${enc}"$'\n'
expect_case sops-without-mac reject secrets.sops.yaml \
  $'value: '"${enc}"$'\n'"${sops_prefix}"$'    lastmodified: "2020-01-01T00:00:00Z"\n    version: 3.9.1\n'

# --- A file whose last value is an age armour block never closed by END at end of file is refused. ---
expect_case unclosed-age-armour reject secrets.sops.yaml \
  $'value: '"${enc}"$'\nsops:\n    lastmodified: "2020-01-01T00:00:00Z"\n    mac: '"${enc}"$'\n    version: 3.9.1\n    unencrypted_suffix: _unencrypted\n    age:\n        - recipient: '"${age_recipient}"$'\n          enc: |\n            -----BEGIN AGE ENCRYPTED FILE-----\n            YWJj\n'
# The same armour left open where the sops: block ends, before the end of the file: the next line is a
# top-level key with an encrypted value, which is fine on its own, so only the unclosed armour refuses it.
expect_case unclosed-age-armour-before-block-end reject secrets.sops.yaml \
  $'value: '"${enc}"$'\nsops:\n    lastmodified: "2020-01-01T00:00:00Z"\n    mac: '"${enc}"$'\n    version: 3.9.1\n    unencrypted_suffix: _unencrypted\n    age:\n        - recipient: '"${age_recipient}"$'\n          enc: |\n            -----BEGIN AGE ENCRYPTED FILE-----\n            YWJj\nafter_block: '"${enc}"$'\n'

# --- An age recipient is age1 followed by exactly 58 letters and digits, no fewer and no more. ---
metadata_with_recipient() {
  printf 'sops:\n    age:\n        - recipient: %s\n          enc: |\n            -----BEGIN AGE ENCRYPTED FILE-----\n            YWJj\n            -----END AGE ENCRYPTED FILE-----\n    unencrypted_suffix: _unencrypted\n    lastmodified: "2020-01-01T00:00:00Z"\n    mac: %s\n    version: 3.9.1\n' \
    "$1" "${enc}"
}
readonly age_recipient_57='age1aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
readonly age_recipient_59='age1aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
readonly age_recipient_long='age1aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
expect_case recipient-58 accept secrets.sops.yaml \
  $'value: '"${enc}"$'\n'"$(metadata_with_recipient "${age_recipient}")"$'\n'
expect_case recipient-57 reject secrets.sops.yaml \
  $'value: '"${enc}"$'\n'"$(metadata_with_recipient "${age_recipient_57}")"$'\n'
expect_case recipient-59 reject secrets.sops.yaml \
  $'value: '"${enc}"$'\n'"$(metadata_with_recipient "${age_recipient_59}")"$'\n'
expect_case recipient-long reject secrets.sops.yaml \
  $'value: '"${enc}"$'\n'"$(metadata_with_recipient "${age_recipient_long}")"$'\n'
# A post-quantum age recipient (age 1.4+ writes age1pq1... recipients by default, about 1,960 characters) is
# refused, and the message names the cause and the age-keygen flag that avoids it.
age_recipient_pq="age1pq1$(printf 'a%.0s' {1..1950})"
readonly age_recipient_pq
expect_case recipient-post-quantum reject secrets.sops.yaml \
  $'value: '"${enc}"$'\n'"$(metadata_with_recipient "${age_recipient_pq}")"$'\n' \
  post-quantum -pq=false

# --- The age list item as sops v3.13.3 writes it: enc: | opens the item, recipient: follows the armour. ---
readonly sops_v3_13_3=$'sops:\n    age:\n        - enc: |\n            -----BEGIN AGE ENCRYPTED FILE-----\n            YWJjZGVmZ2hpamtsbW5vcHFyc3R1dnd4eXphYmNkZWZnaGlqa2xtbm9wcXJzdHV2\n            d3h5ejAxMjM0NTY3ODk=\n            -----END AGE ENCRYPTED FILE-----\n          recipient: '"${age_recipient}"$'\n    lastmodified: "2026-01-01T00:00:00Z"\n    mac: '"${enc}"$'\n    unencrypted_suffix: _unencrypted\n    version: 3.13.3\n'
expect_case sops-v3.13.3-age-enc-first accept secrets.sops.yaml \
  $'value: '"${enc}"$'\n'"${sops_v3_13_3}"
# The - prefix is allowed for enc: | (and recipient:), the keys that open an age list item, and for no other key.
expect_case sops-list-item-mac reject secrets.sops.yaml \
  $'value: '"${enc}"$'\n'"${sops_prefix}${default_rule}"$'    lastmodified: "2020-01-01T00:00:00Z"\n    - mac: '"${enc}"$'\n    version: 3.9.1\n'
expect_case sops-list-item-lastmodified reject secrets.sops.yaml \
  $'value: '"${enc}"$'\n'"${sops_prefix}${default_rule}"$'    - lastmodified: "2020-01-01T00:00:00Z"\n    mac: '"${enc}"$'\n    version: 3.9.1\n'
expect_case sops-list-item-enc-plain reject secrets.sops.yaml \
  $'value: '"${enc}"$'\n'$'sops:\n    age:\n        - enc: changeme\n          recipient: '"${age_recipient}"$'\n'"${default_rule}${sops_suffix}"

# --- *.sops.json is refused, and an unsafe file name is never echoed verbatim. ---
expect_case json-file reject secrets.sops.json $'{}\n'
readonly bad_content=$'db_password: changeme\n'"${metadata}"
expect_reject_safe_name filename-newline $'a\nb.sops.yaml' "${bad_content}"
expect_reject_safe_name filename-escape-byte $'a\x1bb.sops.yaml' "${bad_content}"
expect_reject_safe_name filename-workflow-command $'a\n::warning::b.sops.yaml' "${bad_content}"
expect_reject_safe_name filename-double-colon 'x::warning::y.sops.yaml' "${bad_content}"

# --- A file written by the real sops the host pins (issue #52, item 13). ---
# The fixtures above are hand-written in the shapes sops writes. This one is not: the maintainer encrypts it with
# the real sops v3.13.3 (bootstrap/bootstrap.sh's pin), a throwaway age key and made-up values (changeme), and
# commits it in a commit of their own, as every *.sops.yaml (CLAUDE.md, Project rules), at
#   .github/scripts/tests/fixtures/sops-v3.13.3.sops.yaml
# The check must accept it, so a sops release that writes a new metadata key fails here, in the PR that moves
# the pin, and not on the maintainer's first encrypted file. Until the file exists the case prints SKIP and
# counts as neither passed nor failed. When Renovate moves the sops pin, the maintainer writes the new release's
# fixture under the new version's name and updates the path here.
readonly real_sops_fixture="${test_dir}/fixtures/sops-v3.13.3.sops.yaml"
if [ -f "${real_sops_fixture}" ]; then
  expect_case real-sops-v3.13.3-fixture accept secrets.sops.yaml "$(cat -- "${real_sops_fixture}")"$'\n'
else
  printf 'SKIP real-sops-v3.13.3-fixture: %s does not exist yet (the maintainer writes it with the real sops)\n' \
    ".github/scripts/tests/fixtures/sops-v3.13.3.sops.yaml"
fi

printf 'sops-encrypted-values-test: %d passed, %d failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
