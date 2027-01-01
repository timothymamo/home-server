#!/bin/bash
# Runs on every start of the fail2ban container, before fail2ban itself (linuxserver's /custom-cont-init.d
# hook). Copies the repository's jails, filters and actions (mounted read-only on /seed) into the live
# configuration rather than mounting them there, so fail2ban-ui can still edit them: an edit in the UI lasts
# until the next start, and a lasting change is made in stacks/proxy/fail2ban.
#
# Then writes jail.d/zz-ignoreip.local: a [DEFAULT] ignoreip of fail2ban's own loopbacks and wg-easy's two
# addresses on the wg network, WG_ADDRESS_V4 and WG_ADDRESS_V6 from the container's environment, each only when
# set (issue #153). Every WireGuard client's request reaches Traefik from those addresses, so a ban of one would
# lock every VPN client out at once; a client already holds a WireGuard key, and Authelia's regulation and
# wg-easy's own login still apply (docs/design/security-model.md). Host addresses only: a value with a prefix
# other than /32 or /128, or anything but an address, is refused, and nothing wider (WG_SUBNET_V4/V6,
# HOME_SUBNETS) is ever ignored. A .local in jail.d is read after fail2ban-ui's jail.local, so the UI cannot drop
# the addresses; a jail's own ignoreip still wins for that jail. The jails are copied first and the file removed
# before any value is checked, so a refused value stops the script with the jails in place and no ignoreip of an
# earlier start left behind.
set -euo pipefail

ignore_file=/config/fail2ban/jail.d/zz-ignoreip.local

fail() {
  printf 'seed-config.sh: %s (issue #153)\n' "$1" >&2
  exit 1
}

is_ipv4() {
  local octet
  [[ "$1" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
  for octet in ${1//./ }; do
    [[ "${octet}" =~ ^(0|[1-9][0-9]{0,2})$ ]] && [ "${octet}" -le 255 ] || return 1
  done
}

# Hex groups and colons, at most one ::, eight groups of one to four digits, or fewer with a ::.
is_ipv6() {
  local groups
  [[ "$1" =~ ^[0-9A-Fa-f:]+$ ]] || return 1
  [[ "$1" == *:*:* ]] || return 1
  [[ "$1" != *:::* && "$1" != *::*::* ]] || return 1
  [[ "$1" =~ [0-9A-Fa-f]{5} ]] && return 1
  [[ "$1" =~ ^:[^:] || "$1" =~ [^:]:$ ]] && return 1
  groups="$(printf '%s' "$1" | tr -s ':' '\n' | grep -c . || true)"
  if [[ "$1" == *::* ]]; then
    [ "${groups}" -le 7 ]
  else
    [ "${groups}" -eq 8 ]
  fi
}

# Prints the host address a variable holds (the address alone, or with /32 or /128), or stops the script.
host_address() {
  local name="$1" family="$2" value="$3" address bits
  address="${value%/*}"
  if [ "${address}" != "${value}" ]; then
    bits="${value##*/}"
    if [ "${family}" = 4 ] && [ "${bits}" != 32 ]; then
      fail "${name} is not a single IPv4 address (only /32 is accepted)"
    fi
    if [ "${family}" = 6 ] && [ "${bits}" != 128 ]; then
      fail "${name} is not a single IPv6 address (only /128 is accepted)"
    fi
  fi
  if [ "${family}" = 4 ]; then
    is_ipv4 "${address}" || fail "${name} is not an IPv4 address"
  else
    is_ipv6 "${address}" || fail "${name} is not an IPv6 address"
  fi
  printf '%s' "${address}"
}

for dir in jail.d filter.d action.d; do
  mkdir -p "/config/fail2ban/${dir}"
  cp /seed/"${dir}"/* "/config/fail2ban/${dir}/"
done
chown -R abc:abc /config/fail2ban/jail.d /config/fail2ban/filter.d /config/fail2ban/action.d

rm -f -- "${ignore_file}"

ignore='127.0.0.1/8 ::1'
if [ -n "${WG_ADDRESS_V4-}" ]; then
  address="$(host_address WG_ADDRESS_V4 4 "${WG_ADDRESS_V4}")"
  ignore="${ignore} ${address}"
fi
if [ -n "${WG_ADDRESS_V6-}" ]; then
  address="$(host_address WG_ADDRESS_V6 6 "${WG_ADDRESS_V6}")"
  ignore="${ignore} ${address}"
fi

printf '%s\n' \
  '# Written by seed-config.sh on every start (issue #153): edit stacks/proxy/fail2ban/seed-config.sh instead.' \
  '[DEFAULT]' \
  "ignoreip = ${ignore}" > "${ignore_file}"
chown abc:abc "${ignore_file}"
