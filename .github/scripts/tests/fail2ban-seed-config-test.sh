#!/usr/bin/env bash
# Tests for stacks/proxy/fail2ban/seed-config.sh (issue #153): the seed copies the repository's fail2ban files
# into /config/fail2ban and writes an ignoreip into the fail2ban jail configuration from the fail2ban container's
# environment, so fail2ban ignores the one address every WireGuard client shares at Traefik (WG_ADDRESS_V4 and
# WG_ADDRESS_V6) and never bans the whole VPN:
#   - WG_ADDRESS_V4 and WG_ADDRESS_V6 are each ignored only when set, as a single host address (plain or with
#     /32 or /128), alongside fail2ban's own loopback ignores 127.0.0.1/8 and ::1; WG_SUBNET_V4, WG_SUBNET_V6 and
#     HOME_SUBNETS are never copied into ignoreip;
#   - with neither address set, no WireGuard address is ignored (the ignoreip still keeps the loopback ignores);
#   - a value with a prefix wider than a host address (192.0.2.0/24, 2001:db8::/64) or shell metacharacters is
#     refused: the script exits non-zero with a message on stderr and writes no ignoreip (this test chooses
#     refusal, not reducing the value to a host address).
#
# The script takes its container paths /config and /seed and runs chown abc:abc; this test copies the script into
# a scratch directory with those two fixed paths mapped to scratch folders and a chown stub first on PATH, so
# the real logic runs against a temporary directory and nothing outside it is touched.
#
# Usage: .github/scripts/tests/fail2ban-seed-config-test.sh
# Prints one line per case (PASS <name> or FAIL <name>: <why>) and exits non-zero when any case fails.
set -euo pipefail
export LC_ALL=C

test_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${test_dir}/../../.." && pwd)"
script_src="${repo_root}/stacks/proxy/fail2ban/seed-config.sh"
work="$(mktemp -d)"
# Remove the scratch folder however the script ends; a signal exits through the EXIT trap too.
trap 'rm -rf -- "${work}"' EXIT
trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM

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
run_err=''

prepare_case() {
  local name="$1" case_dir="${work}/$1"
  mkdir -p "${case_dir}/seed/jail.d" "${case_dir}/seed/filter.d" "${case_dir}/seed/action.d" \
    "${case_dir}/config/fail2ban" "${case_dir}/bin"
  printf 'fixture jail\n' > "${case_dir}/seed/jail.d/fixture.local"
  printf 'fixture filter\n' > "${case_dir}/seed/filter.d/fixture.local"
  printf 'fixture action\n' > "${case_dir}/seed/action.d/fixture.local"
  cat > "${case_dir}/bin/chown" <<'STUB'
#!/bin/sh
exit 0
STUB
  chmod 0755 "${case_dir}/bin/chown"
  if [ -f "${script_src}" ]; then
    sed -e "s|/config|${case_dir}/config|g" -e "s|/seed|${case_dir}/seed|g" \
      "${script_src}" > "${case_dir}/seed-config.sh"
  fi
}

run_seed() {
  local name="$1"
  shift
  local case_dir="${work}/${name}"
  local out_file="${work}/${name}.out"
  local err_file="${work}/${name}.err"
  local assignment key value
  prepare_case "${name}"
  run_rc=0
  if (
    unset WG_ADDRESS_V4 WG_ADDRESS_V6 WG_SUBNET_V4 WG_SUBNET_V6 HOME_SUBNETS CONFIG_DIR SEED_DIR
    for assignment in "$@"; do
      key="${assignment%%=*}"
      value="${assignment#*=}"
      export "${key}=${value}"
    done
    export PATH="${case_dir}/bin:${PATH}"
    bash "${case_dir}/seed-config.sh" >"${out_file}" 2>"${err_file}"
  ); then
    run_rc=0
  else
    run_rc=$?
  fi
  run_out="$(cat "${out_file}")"
  run_err="$(cat "${err_file}")"
}

# The uncommented ignoreip lines written under the case's fail2ban config folder.
ignoreip_lines() {
  local case_dir="$1"
  [ -d "${case_dir}/config/fail2ban" ] || return 0
  grep -R -h -E '^[[:space:]]*ignoreip[[:space:]]*=' "${case_dir}/config/fail2ban" 2>/dev/null || true
}

ignoreip_tokens() {
  local case_dir="$1" line value token
  while IFS= read -r line; do
    [ -n "${line}" ] || continue
    value="${line#*=}"
    # Split on whitespace only: fail2ban reads ignoreip as a space-separated list.
    # shellcheck disable=SC2086 # splitting the space-separated ignoreip list on purpose
    set -- ${value}
    for token in "$@"; do
      printf '%s\n' "${token}"
    done
  done < <(ignoreip_lines "${case_dir}")
}

has_token() {
  local case_dir="$1" wanted="$2" token
  while IFS= read -r token; do
    [ -n "${token}" ] && [ "${token}" = "${wanted}" ] && return 0
  done < <(ignoreip_tokens "${case_dir}")
  return 1
}

# A host token: the bare address or the address with its host prefix (/32 or /128), case-insensitive IPv6.
has_host_token() {
  local case_dir="$1" addr="$2" bits="$3" token lower
  while IFS= read -r token; do
    [ -n "${token}" ] || continue
    lower="$(printf '%s' "${token}" | tr '[:upper:]' '[:lower:]')"
    if [ "${lower}" = "${addr}" ] || [ "${lower}" = "${addr}/${bits}" ]; then
      return 0
    fi
  done < <(ignoreip_tokens "${case_dir}")
  return 1
}

# True when an ignoreip line holds the text anywhere (so a forbidden broader subnet or unset WG address is caught
# even when it would be written with or without a prefix).
ignoreip_holds_text() {
  local case_dir="$1" text="$2" lines
  lines="$(ignoreip_lines "${case_dir}")"
  case "${lines}" in
    *"${text}"*) return 0 ;;
  esac
  return 1
}

check_valid_case() {
  local name="$1" v4="$2" v6="$3" problems='' expected token
  shift 3
  local case_dir="${work}/${name}"
  if [ "${run_rc}" -ne 0 ]; then
    problems="${problems}expected exit 0, got ${run_rc}: ${run_out} ${run_err}; "
  fi
  if [ ! -f "${case_dir}/config/fail2ban/jail.d/fixture.local" ]; then
    problems="${problems}seed files were not copied into config/fail2ban/jail.d; "
  fi
  if [ -z "$(ignoreip_lines "${case_dir}")" ]; then
    problems="${problems}no ignoreip line was written under config/fail2ban; "
  fi
  for expected in 127.0.0.1/8 ::1; do
    if ! has_token "${case_dir}" "${expected}"; then
      problems="${problems}ignoreip lacks fail2ban's loopback ignore ${expected}; "
    fi
  done
  if [ -n "${v4}" ] && ! has_host_token "${case_dir}" "${v4}" 32; then
    problems="${problems}ignoreip lacks WG_ADDRESS_V4 ${v4} as a host address; "
  fi
  if [ -n "${v6}" ] && ! has_host_token "${case_dir}" "${v6}" 128; then
    problems="${problems}ignoreip lacks WG_ADDRESS_V6 ${v6} as a host address; "
  fi
  for token in "$@"; do
    if ignoreip_holds_text "${case_dir}" "${token}"; then
      problems="${problems}ignoreip wrongly holds ${token}; "
    fi
  done
  if [ -z "${problems}" ]; then
    record "${name}" 1
  else
    record "${name}" 0 "${problems}"
  fi
}

expect_refused() {
  local name="$1"
  shift
  local case_dir="${work}/${name}" problems=''
  run_seed "${name}" "$@"
  if [ "${run_rc}" -eq 0 ]; then
    problems="${problems}expected a non-zero exit, got 0: ${run_out} ${run_err}; "
  elif [ -z "${run_err}" ]; then
    problems="${problems}expected a message on stderr, got none (stdout: ${run_out}); "
  fi
  if [ -n "$(ignoreip_lines "${case_dir}")" ]; then
    problems="${problems}wrote an ignoreip line despite the refused value; "
  fi
  if [ -e "${case_dir}/pwned" ]; then
    problems="${problems}the shell metacharacters in the value were executed; "
  fi
  if [ -z "${problems}" ]; then
    record "${name}" 1
  else
    record "${name}" 0 "${problems}"
  fi
}

# Both addresses set: ignored as host addresses beside the loopbacks; the wg subnets and HOME_SUBNETS are not.
run_seed both-set \
  "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a" \
  "WG_SUBNET_V4=203.0.113.0/24" "WG_SUBNET_V6=2001:db8::/64" \
  "HOME_SUBNETS=192.0.2.0/24"
check_valid_case both-set 203.0.113.42 2001:db8::2a \
  203.0.113.0/24 2001:db8::/64 192.0.2.0/24

# Only the IPv4 address set: only it is added beside the loopbacks; the IPv6 address is not.
run_seed only-v4-set \
  "WG_ADDRESS_V4=203.0.113.42" \
  "WG_SUBNET_V4=203.0.113.0/24" "WG_SUBNET_V6=2001:db8::/64" \
  "HOME_SUBNETS=192.0.2.0/24"
check_valid_case only-v4-set 203.0.113.42 "" \
  2001:db8::2a 203.0.113.0/24 2001:db8::/64 192.0.2.0/24

# Only the IPv6 address set: only it is added beside the loopbacks; the IPv4 address is not.
run_seed only-v6-set \
  "WG_ADDRESS_V6=2001:db8::2a" \
  "WG_SUBNET_V4=203.0.113.0/24" "WG_SUBNET_V6=2001:db8::/64" \
  "HOME_SUBNETS=192.0.2.0/24"
check_valid_case only-v6-set "" 2001:db8::2a \
  203.0.113.42 203.0.113.0/24 2001:db8::/64 192.0.2.0/24

# Neither address set: the loopbacks stay and no WireGuard address or subnet is ignored.
run_seed neither-set \
  "WG_SUBNET_V4=203.0.113.0/24" "WG_SUBNET_V6=2001:db8::/64" \
  "HOME_SUBNETS=192.0.2.0/24"
check_valid_case neither-set "" "" \
  203.0.113.42 2001:db8::2a 203.0.113.0/24 2001:db8::/64 192.0.2.0/24

# Wider than a host address: refused rather than reduced to 192.0.2.0/32.
expect_refused invalid-v4-cidr \
  "WG_ADDRESS_V4=192.0.2.0/24" "WG_ADDRESS_V6=2001:db8::2a"

# Wider than a host address: refused rather than reduced to 2001:db8::/128.
expect_refused invalid-v6-cidr \
  "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::/64"

# Shell metacharacters are refused, never evaluated (the marker would appear if they were).
invalid_v4_metachar_dir="${work}/invalid-v4-metachar"
expect_refused invalid-v4-metachar \
  "WG_ADDRESS_V4=192.0.2.42;touch ${invalid_v4_metachar_dir}/pwned"
invalid_v6_metachar_dir="${work}/invalid-v6-metachar"
expect_refused invalid-v6-metachar \
  "WG_ADDRESS_V6=2001:db8::2a\$(touch ${invalid_v6_metachar_dir}/pwned)"

printf 'fail2ban-seed-config-test: %d passed, %d failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
