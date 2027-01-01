#!/usr/bin/env bash
# Tests bootstrap/bootstrap.sh's pinned sops SHA-256 values (issue #123 item 3): the two Linux pins and the two
# Darwin pins (sops_sha256_linux_amd64, sops_sha256_linux_arm64, sops_sha256_darwin_amd64, sops_sha256_darwin_arm64)
# are each a double-quoted 64-character lowercase hex value, with the Renovate comment for the same sops_version
# on the line above, as the Linux pins have. Only the format is asserted, never a real digest.
#
# Usage: .github/scripts/tests/bootstrap-sops-pins-test.sh
# Prints one line per case (PASS <name> or FAIL <name>: <why>) and exits non-zero when any case fails.
set -euo pipefail
export LC_ALL=C

test_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${test_dir}/../../.." && pwd)"
bootstrap="${repo_root}/bootstrap/bootstrap.sh"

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

version=""
if [ -f "${bootstrap}" ]; then
  version="$(awk -F'"' '/^sops_version="/ { print $2; exit }' "${bootstrap}")"
fi
if [[ "${version}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  record sops-version 1
else
  record sops-version 0 "expected a sops_version=\"vX.Y.Z\" line in bootstrap/bootstrap.sh, found '${version}'"
fi

for suffix in linux_amd64 linux_arm64 darwin_amd64 darwin_arm64; do
  name="sops_sha256_${suffix}"
  problems=""
  if [ ! -f "${bootstrap}" ]; then
    problems="bootstrap/bootstrap.sh does not exist"
  else
    pin_line_no="$(grep -n -E "^${name}=" "${bootstrap}" | head -n 1 | cut -d: -f1 || true)"
    if [ -z "${pin_line_no}" ]; then
      problems="missing ${name}= line"
    else
      pin_line="$(sed -n "${pin_line_no}p" "${bootstrap}")"
      if [[ ! "${pin_line}" =~ ^${name}=\"[0-9a-f]{64}\"$ ]]; then
        problems="${name} is not a double-quoted 64-character lowercase hex value"
      fi
      if [ "${pin_line_no}" -le 1 ]; then
        problems="${problems}${problems:+; }no line above ${name} for its Renovate comment"
      else
        comment_line="$(sed -n "$((pin_line_no - 1))p" "${bootstrap}")"
        expected_comment="# renovate: datasource=github-release-attachments depName=getsops/sops digestVersion=${version}"
        if [ "${comment_line}" != "${expected_comment}" ]; then
          problems="${problems}${problems:+; }line above ${name} is not '${expected_comment}', found '${comment_line}'"
        fi
      fi
    fi
  fi
  if [ -z "${problems}" ]; then
    record "pin-${suffix}" 1
  else
    record "pin-${suffix}" 0 "${problems}"
  fi
done

printf 'bootstrap-sops-pins-test: %d passed, %d failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
