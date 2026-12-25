#!/usr/bin/env bash
# The encrypted-values check of the secrets backend (prds/8-secrets-backend.md, ADR 0012): every value in every
# encrypted file git tracks, *.sops.yaml or *.sops.yml (never .sops.yaml itself, sops's configuration), is a
# value sops encrypted, and the file carries sops's metadata with an age recipient and its MAC. It reads the
# files' text alone: it needs no key and no sops, and never decrypts.
#
# A file passes when every line outside its top-level sops: block is one of:
#   - empty, or --- on the first line;
#   - a comment sops encrypted (#ENC[...,type:comment]); a plain comment fails, since it could hold a value;
#   - a key with no value on its line (a mapping or a list follows), an encrypted value ENC[AES256_GCM,...],
#     or an empty {} or [];
#   - a list item holding an encrypted value (- ENC[...]).
# Anything else fails: a plain value, a block scalar, a key sops left unencrypted (unencrypted_suffix,
# unencrypted_regex and the like hold plain values, which this project never allows), a tab, a carriage
# return. The sops: block must hold mac: ENC[...] and at least one age recipient. *.sops.json is refused: the
# project keeps its encrypted values in YAML. A failure names the file and the line number, never the line,
# which could be a plain secret.
#
# Usage, from the repository root:
#   .github/scripts/sops-encrypted-values.sh            the files git tracks, as the working tree holds them (CI)
#   .github/scripts/sops-encrypted-values.sh --staged   the files in the index, as staged (a pre-commit hook)
# Runs on bash 3.2 (macOS's /bin/bash), for the maintainer's hook, and later.
set -euo pipefail
export LC_ALL=C GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

staged=0
case "${1-}" in
  '') ;;
  --staged) staged=1 ;;
  *)
    echo >&2 "sops-encrypted-values: usage: $0 [--staged]"
    exit 2
    ;;
esac

# One value sops encrypted with its data key: AES256_GCM, base64 data (empty for an empty string), IV and tag,
# and the value's type.
readonly b64='[A-Za-z0-9+/=]'
readonly enc="ENC\\[AES256_GCM,data:${b64}*,iv:${b64}+,tag:${b64}+,type:(str|int|float|bool|bytes|comment)\\]"
# A key: double-quoted, single-quoted or plain (not starting with a space, #, a quote or -).
readonly key="(\"[^\"]*\"|'[^']*'|[^[:space:]#\"'-][^:]*)"
readonly item_prefix='^[ ]*(-[ ]+)*'
readonly key_re="${item_prefix}${key}:([ ]+(${enc}|\\{\\}|\\[\\]))?[ ]*\$"
readonly list_re="${item_prefix}-[ ]+${enc}[ ]*\$"
readonly comment_re="^[ ]*#${enc}[ ]*\$"
readonly mac_re="^[ ]+mac:[ ]+${enc}[ ]*\$"
readonly recipient_re='^[ ]+(-[ ]+)?recipient:[ ]+age1[0-9a-z]+[ ]*$'

failed=0

fail_file() {
  echo >&2 "sops-encrypted-values: $1: $2"
  failed=1
}

# Prints the file's content: the index's copy with --staged, else the working tree's.
content() {
  if [ "${staged}" -eq 1 ]; then
    git --no-replace-objects cat-file blob ":$1"
  else
    cat -- "$1"
  fi
}

check_file() {
  local file="$1" line n=0 in_sops=0 seen_sops=0 seen_mac=0 seen_recipient=0 bad=''
  while IFS= read -r line || [ -n "${line}" ]; do
    n=$((n + 1))
    if [ "${in_sops}" -eq 1 ]; then
      case "${line}" in
        '' | ' '*)
          [[ "${line}" =~ ${mac_re} ]] && seen_mac=1
          [[ "${line}" =~ ${recipient_re} ]] && seen_recipient=1
          continue
          ;;
        *) in_sops=0 ;;
      esac
    fi
    if [ "${line}" = 'sops:' ]; then
      in_sops=1
      seen_sops=1
      continue
    fi
    if [ -z "${line}" ] || { [ "${n}" -eq 1 ] && [ "${line}" = '---' ]; }; then
      continue
    fi
    if [[ "${line}" =~ ${comment_re} ]] || [[ "${line}" =~ ${key_re} ]] || [[ "${line}" =~ ${list_re} ]]; then
      continue
    fi
    bad+="${bad:+, }${n}"
  done < <(content "${file}")
  if [ -n "${bad}" ]; then
    fail_file "${file}" "line(s) ${bad} hold a value or comment that is not encrypted (the lines are not shown)"
  fi
  if [ "${seen_sops}" -eq 0 ]; then
    fail_file "${file}" "has no top-level sops: metadata: encrypt it with sops"
  else
    [ "${seen_mac}" -eq 1 ] || fail_file "${file}" "its sops: metadata holds no encrypted mac"
    [ "${seen_recipient}" -eq 1 ] || fail_file "${file}" "its sops: metadata names no age recipient"
  fi
}

count=0
while IFS= read -r -d '' file; do
  case "${file##*/}" in
    .sops.yaml | .sops.yml) continue ;;
    *.sops.yaml | *.sops.yml)
      count=$((count + 1))
      check_file "${file}"
      ;;
    *.sops.json)
      count=$((count + 1))
      fail_file "${file}" "is JSON: the project keeps its encrypted values in *.sops.yaml"
      ;;
  esac
done < <(git --no-replace-objects ls-files -z)

if [ "${failed}" -ne 0 ]; then
  echo >&2 "sops-encrypted-values: the check failed: encrypt every value with sops (docs/guides/add-a-secret.md)"
  exit 1
fi
echo "sops-encrypted-values: ${count} encrypted file(s), every value encrypted"
