#!/usr/bin/env bash
# Tests for stacks/proxy/fail2ban/seed-config.sh (issue #153): the seed copies the repository's fail2ban files
# into /config/fail2ban and writes an ignoreip into the fail2ban jail configuration from the fail2ban container's
# environment, so fail2ban ignores the one address every WireGuard client shares at Traefik (WG_ADDRESS_V4 and
# WG_ADDRESS_V6) and never bans the whole VPN:
#   - WG_ADDRESS_V4 and WG_ADDRESS_V6 are each ignored only when set, as a single host address (plain or with
#     /32 or /128), alongside fail2ban's own loopback ignores 127.0.0.1/8 and ::1; WG_SUBNET_V4, WG_SUBNET_V6 and
#     HOME_SUBNETS are never copied into ignoreip;
#   - the WireGuard addresses are ignored only in the Traefik jails (the seed's jail.d files with banaction
#     docker-user, or a traefik- jail name): no [DEFAULT] section and no non-Traefik jail such as sshd ignores
#     them, so a ban on sshd from the VPN still works while a WG address is never banned at Traefik;
#   - the written ignoreip file holds exactly the discovered Traefik jail sections and nothing else: no [DEFAULT],
#     no [@global]/[INCLUDES] and no extra section, even in a case with loopbacks only;
#   - with neither address set, no WireGuard address is ignored (the Traefik jails still keep the loopback
#     ignores);
#   - the seed's jail.d has no docker-user jail at all, sets banaction = docker-user in [DEFAULT], or names a
#     docker-user jail outside [A-Za-z0-9_-]: the script refuses (non-zero exit, stderr message, no ignoreip file
#     and no WireGuard address written);
#   - a seed jail line with banaction = docker-user before any section header (a file sorting after sshd.local)
#     never gives the sshd section the WireGuard addresses: the script refuses or writes without sshd;
#   - section headers in the seed's jail.d are read the way fail2ban's configparser reads them, refusing
#     anything else: an indented [sshd] line after an option line inside a Traefik section, a [sshd] # note
#     header and a malformed [a]b] header each followed by banaction = docker-user are refused (non-zero exit,
#     stderr message, no zz-ignoreip.local, no WireGuard address written and never an ignoreip for sshd);
#   - when a section sets banaction more than once, fail2ban's effective value is the last one: a section
#     setting banaction = docker-user and later banaction = iptables-multiport must not get an ignoreip section
#     (refusal or simply no section), while the reverse order (iptables-multiport then docker-user) gets its
#     section or is refused;
#   - a file fail2ban does not read (*.conf and *.local are read; README or x.txt is not) with a docker-user
#     section is either refused or ignored, never written as a section;
#   - discovery accepts a section whose uncommented banaction is `docker-user` or `docker-user[pars]` (whitespace
#     around `=`: none or any; trailing # comment allowed), e.g. banaction=docker-user and
#     banaction = docker-user[port="80,443"], and refuses any other uncommented mention of docker-user in a seed
#     jail file (e.g. action = docker-user) rather than silently skipping it: every section that bans through
#     docker-user gets the ignoreip, or the script refuses;
#   - a value with a prefix wider than a host address (192.0.2.0/24, 192.0.2.42/0, 2001:db8::/64), an IPv4-mapped
#     IPv6 address (::ffff:192.0.2.42), whitespace, a newline or shell metacharacters is refused: the script
#     exits non-zero with a message on stderr, leaves no ignoreip behind (even one an earlier start wrote) and
#     ignores no WireGuard address (this test chooses refusal, not reducing the value to a host address).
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
  # The repository's real jails, so the test derives the Traefik jail names from the seed dir instead of
  # hard-coding them.
  cp "${repo_root}/stacks/proxy/fail2ban/jail.d/"* "${case_dir}/seed/jail.d/"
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

execute_seed() {
  local name="$1"
  shift
  local case_dir="${work}/${name}"
  local out_file="${work}/${name}.out"
  local err_file="${work}/${name}.err"
  local assignment key value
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

run_seed() {
  local name="$1"
  shift
  prepare_case "${name}"
  execute_seed "${name}" "$@"
}

# The uncommented ignoreip lines written under the case's fail2ban config folder.
ignoreip_lines() {
  local case_dir="$1"
  [ -d "${case_dir}/config/fail2ban" ] || return 0
  grep -R -h -E '^[[:space:]]*ignoreip[[:space:]]*=' "${case_dir}/config/fail2ban" 2>/dev/null || true
}

# The Traefik jail sections the test reads from the seed's jail.d files fail2ban reads (*.conf and *.local):
# those whose section sets banaction = docker-user (or docker-user[pars]), or whose section name starts with
# traefik-.
seed_traefik_jails() {
  local case_dir="$1" file
  for file in "${case_dir}"/seed/jail.d/*.conf "${case_dir}"/seed/jail.d/*.local; do
    [ -f "${file}" ] || continue
    awk '
      function emit() {
        if (section != "" && (section ~ /^traefik-/ || docker_user)) print section
      }
      /^[[:space:]]*\[[^]]+\][[:space:]]*$/ {
        emit()
        section = $0
        sub(/^[[:space:]]*\[/, "", section)
        sub(/\][[:space:]]*$/, "", section)
        docker_user = 0
        next
      }
      section != "" && /^[[:space:]]*banaction[[:space:]]*=/ {
        docker_user = ($0 ~ /^[[:space:]]*banaction[[:space:]]*=[[:space:]]*docker-user(\[[^]]*\])?[[:space:]]*(#.*)?[[:space:]]*$/)
      }
      END { emit() }
    ' "${file}"
  done | sort -u
}

# Every section in the written ignoreip file; @global marks ignoreip lines before the first section header.
written_sections() {
  local case_dir="$1"
  local file="${case_dir}/config/fail2ban/jail.d/zz-ignoreip.local"
  [ -f "${file}" ] || return 0
  awk '
    /^[[:space:]]*\[[^]]+\][[:space:]]*$/ {
      s = $0
      sub(/^[[:space:]]*\[/, "", s)
      sub(/\][[:space:]]*$/, "", s)
      in_section = 1
      print s
      next
    }
    /^[[:space:]]*ignoreip[[:space:]]*=/ && !in_section { print "@global" }
  ' "${file}" | sort -u
}

# The uncommented ignoreip lines of one section of the written ignoreip file.
section_ignoreip_lines() {
  local case_dir="$1" section="$2"
  local file="${case_dir}/config/fail2ban/jail.d/zz-ignoreip.local"
  [ -f "${file}" ] || return 0
  awk -v wanted="${section}" '
    /^[[:space:]]*\[[^]]+\][[:space:]]*$/ {
      s = $0
      sub(/^[[:space:]]*\[/, "", s)
      sub(/\][[:space:]]*$/, "", s)
      current = s
      in_section = 1
      next
    }
    {
      sec = in_section ? current : "@global"
      if (sec == wanted && $0 ~ /^[[:space:]]*ignoreip[[:space:]]*=/) print
    }
  ' "${file}"
}

section_ignoreip_tokens() {
  local case_dir="$1" section="$2" line value token
  while IFS= read -r line; do
    [ -n "${line}" ] || continue
    value="${line#*=}"
    # Split on whitespace only: fail2ban reads ignoreip as a space-separated list.
    # shellcheck disable=SC2086 # splitting the space-separated ignoreip list on purpose
    set -- ${value}
    for token in "$@"; do
      printf '%s\n' "${token}"
    done
  done < <(section_ignoreip_lines "${case_dir}" "${section}")
}

section_has_token() {
  local case_dir="$1" section="$2" wanted="$3" token
  while IFS= read -r token; do
    [ -n "${token}" ] && [ "${token}" = "${wanted}" ] && return 0
  done < <(section_ignoreip_tokens "${case_dir}" "${section}")
  return 1
}

# A host token in a section: the bare address or the address with its host prefix (/32 or /128), case-insensitive
# IPv6.
section_has_host_token() {
  local case_dir="$1" section="$2" addr="$3" bits="$4" token lower
  while IFS= read -r token; do
    [ -n "${token}" ] || continue
    lower="$(printf '%s' "${token}" | tr '[:upper:]' '[:lower:]')"
    if [ "${lower}" = "${addr}" ] || [ "${lower}" = "${addr}/${bits}" ]; then
      return 0
    fi
  done < <(section_ignoreip_tokens "${case_dir}" "${section}")
  return 1
}

# True when a section's ignoreip line holds the text anywhere (so a forbidden broader subnet, unset WG address or
# WireGuard address in a non-Traefik section is caught even when it would be written with or without a prefix).
section_holds_text() {
  local case_dir="$1" section="$2" text="$3" lines
  lines="$(section_ignoreip_lines "${case_dir}" "${section}")"
  case "${lines}" in
    *"${text}"*) return 0 ;;
  esac
  return 1
}

# True when an ignoreip line anywhere under config/fail2ban holds the text (so a forbidden broader subnet or unset
# WG address is caught even when it would be written with or without a prefix).
ignoreip_holds_text() {
  local case_dir="$1" text="$2" lines
  lines="$(ignoreip_lines "${case_dir}")"
  case "${lines}" in
    *"${text}"*) return 0 ;;
  esac
  return 1
}

check_valid_case() {
  local name="$1" v4="$2" v6="$3" problems='' expected token section traefik_sections
  shift 3
  local case_dir="${work}/${name}"
  local ignore_file="${case_dir}/config/fail2ban/jail.d/zz-ignoreip.local"
  if [ "${run_rc}" -ne 0 ]; then
    problems="${problems}expected exit 0, got ${run_rc}: ${run_out} ${run_err}; "
  fi
  if [ ! -f "${case_dir}/config/fail2ban/jail.d/fixture.local" ]; then
    problems="${problems}seed files were not copied into config/fail2ban/jail.d; "
  fi
  if [ ! -f "${ignore_file}" ]; then
    problems="${problems}no ignoreip file was written at jail.d/zz-ignoreip.local; "
  fi
  traefik_sections="$(seed_traefik_jails "${case_dir}")"
  if [ -z "${traefik_sections}" ]; then
    problems="${problems}no Traefik jail sections were found in the seed jail.d; "
  fi
  while IFS= read -r section; do
    [ -n "${section}" ] || continue
    if ! grep -Fxq -- "${section}" <<<"${traefik_sections}"; then
      if [ "${section}" = "@global" ]; then
        problems="${problems}the written ignoreip file holds an ignoreip outside any section; "
      else
        problems="${problems}the written ignoreip file holds the unexpected section [${section}]; "
      fi
    fi
  done <<<"$(written_sections "${case_dir}")"
  while IFS= read -r section; do
    [ -n "${section}" ] || continue
    if ! grep -Fxq -- "${section}" <<<"$(written_sections "${case_dir}")"; then
      problems="${problems}the written ignoreip file lacks the Traefik jail section [${section}]; "
      continue
    fi
    for expected in 127.0.0.1/8 ::1; do
      if ! section_has_token "${case_dir}" "${section}" "${expected}"; then
        problems="${problems}[${section}] ignoreip lacks fail2ban's loopback ignore ${expected}; "
      fi
    done
    if [ -n "${v4}" ] && ! section_has_host_token "${case_dir}" "${section}" "${v4}" 32; then
      problems="${problems}[${section}] ignoreip lacks WG_ADDRESS_V4 ${v4} as a host address; "
    fi
    if [ -n "${v6}" ] && ! section_has_host_token "${case_dir}" "${section}" "${v6}" 128; then
      problems="${problems}[${section}] ignoreip lacks WG_ADDRESS_V6 ${v6} as a host address; "
    fi
  done <<<"${traefik_sections}"
  while IFS= read -r section; do
    [ -n "${section}" ] || continue
    case "
${traefik_sections}
" in
    *"
${section}
"*) continue ;;
    esac
    if [ -n "${v4}" ] && section_holds_text "${case_dir}" "${section}" "${v4}"; then
      problems="${problems}the non-Traefik section [${section}] ignores WG_ADDRESS_V4 ${v4}; "
    fi
    if [ -n "${v6}" ] && section_holds_text "${case_dir}" "${section}" "${v6}"; then
      problems="${problems}the non-Traefik section [${section}] ignores WG_ADDRESS_V6 ${v6}; "
    fi
  done < <(written_sections "${case_dir}")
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

assert_refused() {
  local name="$1"
  shift
  local case_dir="${work}/${name}" problems='' text
  if [ "${run_rc}" -eq 0 ]; then
    problems="${problems}expected a non-zero exit, got 0: ${run_out} ${run_err}; "
  elif [ -z "${run_err}" ]; then
    problems="${problems}expected a message on stderr, got none (stdout: ${run_out}); "
  fi
  if [ -n "$(ignoreip_lines "${case_dir}")" ]; then
    problems="${problems}wrote or left an ignoreip line despite the refusal; "
  fi
  if [ -e "${case_dir}/config/fail2ban/jail.d/zz-ignoreip.local" ]; then
    problems="${problems}left jail.d/zz-ignoreip.local behind despite the refusal; "
  fi
  if [ -e "${case_dir}/pwned" ]; then
    problems="${problems}the shell metacharacters in the value were executed; "
  fi
  for text in "$@"; do
    if grep -R -F -q -- "${text}" "${case_dir}/config/fail2ban" 2>/dev/null; then
      problems="${problems}copied or wrote ${text} under config/fail2ban despite the refusal; "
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
  run_seed "${name}" "$@"
  assert_refused "${name}"
}

# The script may refuse these seeds (non-zero, a stderr message and nothing written) or accept them and write the
# expected Traefik sections exactly; both outcomes are allowed.
check_refused_or_valid() {
  local name="$1" v4="$2" v6="$3"
  shift 3
  if [ "${run_rc}" -ne 0 ]; then
    assert_refused "${name}" "${v4}" "${v6}"
  else
    check_valid_case "${name}" "${v4}" "${v6}" "$@"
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

# Each address given with its host prefix (/32 or /128): accepted and written as the bare host address in the
# Traefik jails.
run_seed host-prefixes-accepted \
  "WG_ADDRESS_V4=192.0.2.42/32" "WG_ADDRESS_V6=2001:db8::2a/128"
check_valid_case host-prefixes-accepted 192.0.2.42 2001:db8::2a

# Discovery accepts banaction=docker-user without spaces around the equals sign: [traefik-extra] gets its
# ignoreip section.
prepare_case discovery-banaction-no-spaces
printf '[traefik-extra]\nbanaction=docker-user\n' \
  > "${work}/discovery-banaction-no-spaces/seed/jail.d/zz-extra.local"
execute_seed discovery-banaction-no-spaces \
  "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a"
check_valid_case discovery-banaction-no-spaces 203.0.113.42 2001:db8::2a

# Discovery accepts docker-user with action parameters: [traefik-params] gets its ignoreip section.
prepare_case discovery-banaction-params
printf '[traefik-params]\nbanaction = docker-user[port="80,443"]\n' \
  > "${work}/discovery-banaction-params/seed/jail.d/zz-params.local"
execute_seed discovery-banaction-params \
  "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a"
check_valid_case discovery-banaction-params 203.0.113.42 2001:db8::2a

# An uncommented mention of docker-user in a form the script does not recognise (action = docker-user) is
# refused, never silently skipped.
prepare_case unrecognised-docker-user-form
printf '[traefik-custom]\naction = docker-user\n' \
  > "${work}/unrecognised-docker-user-form/seed/jail.d/zz-action.local"
execute_seed unrecognised-docker-user-form \
  "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a"
assert_refused unrecognised-docker-user-form 203.0.113.42 2001:db8::2a

# No docker-user jail at all in the seed (the real Traefik jail files are removed): refused, nothing written.
no_docker_user_case="${work}/no-docker-user-jail"
prepare_case no-docker-user-jail
for seed_jail in "${no_docker_user_case}"/seed/jail.d/*; do
  [ -f "${seed_jail}" ] || continue
  if grep -Eq '^[[:space:]]*banaction[[:space:]]*=[[:space:]]*docker-user' "${seed_jail}"; then
    rm -f -- "${seed_jail}"
  fi
done
execute_seed no-docker-user-jail \
  "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a"
assert_refused no-docker-user-jail 203.0.113.42 2001:db8::2a

# banaction = docker-user in [DEFAULT] is refused: it would apply to every jail, sshd included.
prepare_case default-docker-user
printf '[DEFAULT]\nbanaction = docker-user\n' \
  > "${work}/default-docker-user/seed/jail.d/zz-default.local"
execute_seed default-docker-user \
  "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a"
assert_refused default-docker-user 203.0.113.42 2001:db8::2a

# A docker-user jail whose section name is outside [A-Za-z0-9_-] (a space here) is refused.
prepare_case bad-jail-name
printf '[bad name]\nbanaction = docker-user\n' \
  > "${work}/bad-jail-name/seed/jail.d/zz-bad-name.local"
execute_seed bad-jail-name \
  "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a"
assert_refused bad-jail-name 203.0.113.42 2001:db8::2a

# A file sorting after sshd.local (t.conf) whose first line, before any section header, is
# banaction = docker-user must never attribute the WireGuard addresses to sshd: the script refuses or writes
# without sshd.
prepare_case cross-file-leading-banaction
printf 'banaction = docker-user\n' \
  > "${work}/cross-file-leading-banaction/seed/jail.d/t.conf"
execute_seed cross-file-leading-banaction \
  "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a"
check_refused_or_valid cross-file-leading-banaction 203.0.113.42 2001:db8::2a

# A file fail2ban does not read (README, x.txt) holding docker-user sections is refused or ignored, never
# discovered as a written section.
prepare_case unread-jail-files
printf '[traefik-readme]\nbanaction = docker-user\n' \
  > "${work}/unread-jail-files/seed/jail.d/README"
printf '[traefik-txt]\nbanaction = docker-user\n' \
  > "${work}/unread-jail-files/seed/jail.d/x.txt"
execute_seed unread-jail-files \
  "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a"
check_refused_or_valid unread-jail-files 203.0.113.42 2001:db8::2a

# Fail2ban's configparser reads section headers differently from an awk pattern that allows indentation or
# trailing text: each of these crafted seeds is refused rather than attributing docker-user to the wrong
# section or letting an sshd ignoreip appear.
prepare_case malformed-indented-sshd-header
printf '[traefik-indented]\nsomething = value\n [sshd]\nbanaction = docker-user\n' \
  > "${work}/malformed-indented-sshd-header/seed/jail.d/zz-indented.local"
execute_seed malformed-indented-sshd-header \
  "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a"
assert_refused malformed-indented-sshd-header 203.0.113.42 2001:db8::2a

prepare_case malformed-sshd-header-trailing-note
printf '[traefik-header-note]\nbanaction = docker-user\n[sshd] # note\nbanaction = docker-user\n' \
  > "${work}/malformed-sshd-header-trailing-note/seed/jail.d/zz-trailing-note.local"
execute_seed malformed-sshd-header-trailing-note \
  "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a"
assert_refused malformed-sshd-header-trailing-note 203.0.113.42 2001:db8::2a

prepare_case malformed-bracket-header
printf '[traefik-bracket]\nbanaction = docker-user\n[a]b]\nbanaction = docker-user\n' \
  > "${work}/malformed-bracket-header/seed/jail.d/zz-bracket.local"
execute_seed malformed-bracket-header \
  "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a"
assert_refused malformed-bracket-header 203.0.113.42 2001:db8::2a

# A section that sets banaction twice has fail2ban's last value effective: docker-user then iptables-multiport
# must not get an ignoreip section (the script may refuse instead), never be written with the WireGuard
# addresses.
prepare_case banaction-docker-then-iptables
printf '[order-iptables-last]\nbanaction = docker-user\nbanaction = iptables-multiport\n' \
  > "${work}/banaction-docker-then-iptables/seed/jail.d/zz-order-iptables.local"
execute_seed banaction-docker-then-iptables \
  "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a"
check_refused_or_valid banaction-docker-then-iptables 203.0.113.42 2001:db8::2a

# The reverse order, iptables-multiport then docker-user: the effective docker-user section gets its ignoreip
# section (the script may refuse instead).
prepare_case banaction-iptables-then-docker
printf '[order-docker-last]\nbanaction = iptables-multiport\nbanaction = docker-user\n' \
  > "${work}/banaction-iptables-then-docker/seed/jail.d/zz-order-docker.local"
execute_seed banaction-iptables-then-docker \
  "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a"
check_refused_or_valid banaction-iptables-then-docker 203.0.113.42 2001:db8::2a

# Wider than a host address: refused rather than reduced to 192.0.2.0/32.
expect_refused invalid-v4-cidr \
  "WG_ADDRESS_V4=192.0.2.0/24" "WG_ADDRESS_V6=2001:db8::2a"

# A zero prefix is wider than a host address too.
expect_refused invalid-v4-zero-prefix \
  "WG_ADDRESS_V4=192.0.2.42/0" "WG_ADDRESS_V6=2001:db8::2a"

# A value holding whitespace could smuggle a second address into the ignoreip list: refused.
expect_refused invalid-v4-space \
  "WG_ADDRESS_V4=192.0.2.42 198.51.100.1" "WG_ADDRESS_V6=2001:db8::2a"

# A value holding a newline could break the written file into a new directive: refused.
expect_refused invalid-v4-newline \
  $'WG_ADDRESS_V4=192.0.2.42\n198.51.100.1' "WG_ADDRESS_V6=2001:db8::2a"

# Wider than a host address: refused rather than reduced to 2001:db8::/128.
expect_refused invalid-v6-cidr \
  "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::/64"

# An IPv4-mapped IPv6 address is not one of wg-easy's host addresses: refused.
expect_refused invalid-v6-mapped-v4 \
  "WG_ADDRESS_V4=192.0.2.42" "WG_ADDRESS_V6=::ffff:192.0.2.42"

# A refused value removes the ignoreip file an earlier start left behind (fail-closed): the stale WireGuard
# address is no longer ignored and the file is gone.
stale_ignore_dir="${work}/refused-removes-stale-ignoreip/config/fail2ban/jail.d"
mkdir -p "${stale_ignore_dir}"
printf '[traefik-auth]\nignoreip = 127.0.0.1/8 ::1 203.0.113.42\n' > "${stale_ignore_dir}/zz-ignoreip.local"
expect_refused refused-removes-stale-ignoreip \
  "WG_ADDRESS_V4=192.0.2.42/0" "WG_ADDRESS_V6=2001:db8::2a"

# Shell metacharacters are refused, never evaluated (the marker would appear if they were).
invalid_v4_metachar_dir="${work}/invalid-v4-metachar"
expect_refused invalid-v4-metachar \
  "WG_ADDRESS_V4=192.0.2.42;touch ${invalid_v4_metachar_dir}/pwned"
invalid_v6_metachar_dir="${work}/invalid-v6-metachar"
expect_refused invalid-v6-metachar \
  "WG_ADDRESS_V6=2001:db8::2a\$(touch ${invalid_v6_metachar_dir}/pwned)"

printf 'fail2ban-seed-config-test: %d passed, %d failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
