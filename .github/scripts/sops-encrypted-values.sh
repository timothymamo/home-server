#!/usr/bin/env bash
# The encrypted-values check of the secrets backend (prds/8-secrets-backend.md, ADR 0012): every value in every
# encrypted file git tracks, *.sops.yaml or *.sops.yml (never .sops.yaml itself, sops's configuration), is a
# value sops encrypted, and the file carries sops's metadata with an age recipient and its MAC. It reads the
# files' text alone: it needs no key and no sops, and never decrypts.
#
# It is a shape check, against a plain value committed by mistake: it is not the gate against agents. Anyone can
# encrypt to the recipients, so a file that passes here may still hold a value its author chose; who may change
# an encrypted file is the identity check's (.github/scripts/sops-identity.sh).
#
# A file passes when every line outside its top-level sops: block is one of:
#   - empty, or --- on the first line;
#   - a comment sops encrypted (#ENC[...,type:comment]); a plain comment fails, since it could hold a value;
#   - a key with no value on its line (a mapping or a list follows), an encrypted value ENC[AES256_GCM,...],
#     or an empty {} or []; the key an identifier ([A-Za-z_][A-Za-z0-9_.-]*), plain or quoted, so no value can
#     hide in a key;
#   - a list item holding an encrypted value (- ENC[...]).
# Anything else fails: a plain value, a block scalar, an anchor, a tag, a tab, a carriage return. Every line of
# the sops: block is one of the shapes sops writes for an age-only file, and nothing else: age:, an age
# recipient's list item, opened by either of its keys (- recipient: age1... and then enc: |, or - enc: | and
# then recipient: age1... after the armour, as sops v3.13.3 writes it), its enc: | and the age armour under it
# (the BEGIN and END lines and base64 between them), lastmodified, mac: ENC[...], version, and unencrypted_suffix: _unencrypted, sops's default when
# .sops.yaml sets no other rule. Any other crypt rule (encrypted_regex and the like), another key group (kms,
# pgp, ...) or a plain comment fails. A key sops left unencrypted holds a plain value, which the lines above
# already refuse. The sops: block must hold mac: ENC[...] and at least one age recipient. *.sops.json is
# refused: the project keeps its encrypted values in YAML. A failure names the file, every byte outside
# [A-Za-z0-9._/-] shown as ?, so no newline, control byte or :: workflow command reaches the log, and the line
# number, never the line, which could be a plain secret.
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
# A key: an identifier, plain, double-quoted or single-quoted.
readonly ident='[A-Za-z_][A-Za-z0-9_.-]*'
readonly key="(${ident}|\"${ident}\"|'${ident}')"
readonly item_prefix='^[ ]*(-[ ]+)*'
readonly key_re="${item_prefix}${key}:([ ]+(${enc}|\\{\\}|\\[\\]))?[ ]*\$"
readonly list_re="${item_prefix}-[ ]+${enc}[ ]*\$"
readonly comment_re="^[ ]*#${enc}[ ]*\$"
# The lines of the sops: block (indented, since the block is a top-level mapping).
readonly mac_re="^[ ]+mac:[ ]+${enc}[ ]*\$"
# An X25519 age recipient: age1 and 58 Bech32 characters, no more and no fewer (the host's identity is X25519,
# PRD #8; a post-quantum age1pq1 recipient is refused, and would need this widened).
readonly recipient_re='^[ ]+(-[ ]+)?recipient:[ ]+age1[0-9a-z]{58}[ ]*$'
# A post-quantum recipient, refused as above; matched only to say why in the refusal.
readonly recipient_pq_re='^[ ]+(-[ ]+)?recipient:[ ]+age1pq1'
readonly age_re='^[ ]+age:[ ]*$'
readonly enc_key_re='^[ ]+(-[ ]+)?enc:[ ]+\|[ ]*$'
readonly armour_begin_re='^[ ]+-----BEGIN AGE ENCRYPTED FILE-----[ ]*$'
readonly armour_end_re='^[ ]+-----END AGE ENCRYPTED FILE-----[ ]*$'
readonly armour_body_re='^[ ]+[A-Za-z0-9+/]+={0,2}[ ]*$'
readonly lastmodified_re='^[ ]+lastmodified:[ ]+("[0-9T:.+Z-]+"|'"'"'[0-9T:.+Z-]+'"'"'|[0-9T:.+Z-]+)[ ]*$'
readonly version_re='^[ ]+version:[ ]+("[0-9.]+"|'"'"'[0-9.]+'"'"'|[0-9.]+)[ ]*$'
readonly suffix_re='^[ ]+unencrypted_suffix:[ ]+_unencrypted[ ]*$'

failed=0

# A file name as printed: every byte outside [A-Za-z0-9._/-] shown as ?, so a name can never carry a newline, a
# control byte or a :: workflow command into the log.
shown_name() {
  printf '%s' "${1//[^A-Za-z0-9._\/-]/?}"
}

fail_file() {
  echo >&2 "sops-encrypted-values: $(shown_name "$1"): $2"
  failed=1
}

# Succeeds when the line is one of the shapes sops writes in the sops: block of an age-only file; armour is 1
# between an armour's BEGIN and END lines, and is updated.
armour=0
sops_line_ok() {
  local line="$1"
  if [ "${armour}" -eq 1 ]; then
    if [[ "${line}" =~ ${armour_end_re} ]]; then
      armour=0
      return 0
    fi
    [[ "${line}" =~ ${armour_body_re} ]]
    return
  fi
  if [[ "${line}" =~ ${armour_begin_re} ]]; then
    armour=1
    return 0
  fi
  [ -z "${line}" ] || [[ "${line}" =~ ${age_re} ]] || [[ "${line}" =~ ${recipient_re} ]] ||
    [[ "${line}" =~ ${enc_key_re} ]] || [[ "${line}" =~ ${lastmodified_re} ]] ||
    [[ "${line}" =~ ${mac_re} ]] || [[ "${line}" =~ ${version_re} ]] || [[ "${line}" =~ ${suffix_re} ]]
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
  local file="$1" line n=0 in_sops=0 seen_sops=0 seen_mac=0 seen_recipient=0 seen_pq=0 bad=''
  armour=0
  while IFS= read -r line || [ -n "${line}" ]; do
    n=$((n + 1))
    if [ "${in_sops}" -eq 1 ]; then
      case "${line}" in
        '' | ' '*)
          if sops_line_ok "${line}"; then
            [[ "${line}" =~ ${mac_re} ]] && seen_mac=1
            [[ "${line}" =~ ${recipient_re} ]] && seen_recipient=1
          else
            [[ "${line}" =~ ${recipient_pq_re} ]] && seen_pq=1
            bad+="${bad:+, }${n}"
          fi
          continue
          ;;
        *)
          # The block ends here: an armour it opened and never closed is not a shape sops writes.
          [ "${armour}" -eq 0 ] || bad+="${bad:+, }${n}"
          armour=0
          in_sops=0
          ;;
      esac
    fi
    if [ "${line}" = 'sops:' ]; then
      # A second sops: block is a duplicate key, which a YAML reader may resolve either way.
      [ "${seen_sops}" -eq 0 ] || bad+="${bad:+, }${n}"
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
  if [ "${armour}" -eq 1 ]; then
    fail_file "${file}" "its sops: metadata opens an age armour block it never closes"
  fi
  if [ -n "${bad}" ]; then
    fail_file "${file}" "line(s) ${bad} hold a value, key or comment that is not encrypted, or sops: metadata other than an age-only file's (the lines are not shown)"
  fi
  if [ "${seen_sops}" -eq 0 ]; then
    fail_file "${file}" "has no top-level sops: metadata: encrypt it with sops"
  else
    [ "${seen_mac}" -eq 1 ] || fail_file "${file}" "its sops: metadata holds no encrypted mac"
    [ "${seen_recipient}" -eq 1 ] || fail_file "${file}" "its sops: metadata names no age recipient"
  fi
  if [ "${seen_pq}" -eq 1 ]; then
    fail_file "${file}" "its sops: metadata names a post-quantum age recipient (age1pq1...), which is not accepted yet: make an X25519 key with age-keygen -pq=false (docs/guides/add-a-secret.md)"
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
