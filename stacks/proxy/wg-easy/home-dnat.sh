#!/bin/sh
# WireGuard clients to Traefik's home-only names (issue #148), run in wg-easy's network namespace at every start,
# before wg-easy's own entrypoint (stacks/proxy/compose.yaml). A client resolves a home-only name to the host's
# LAN address; without these rules its packet leaves wg-easy for the host, which DNATs it to Traefik on proxy-net
# and masquerades it to proxy-net's gateway, an address every container shares, and home-only refuses it.
#
# For each address in HOST_LAN_ADDRESSES (comma-separated, IPv4 or IPv6), in table nat:
#   PREROUTING:  tcp from wg0 to that address on port 80 or 443 is DNATed to Traefik's own address on the wg
#                network (TRAEFIK_WG_ADDRESS_V4 or _V6), so it never reaches the host;
#   POSTROUTING: that traffic, from any source outside the wg network (a client), is SNATed to wg-easy's own
#                address on it (WG_ADDRESS_V4 or _V6), the one address HOME_SUBNETS holds for the VPN.
# The rules match by address, never by the name of wg-easy's interfaces: Docker does not keep their order.
# wg-easy's PostUp appends its own MASQUERADE (-A) and its PostDown deletes only that rule (-D); it never flushes
# the nat table, so these rules stay first in POSTROUTING across an interface restart. Each rule is checked (-C)
# before it is added, so a second run adds nothing. Every value is checked before any rule: a bad value stops the
# container with a message, never half the rules.
set -eu

fail() {
  printf 'home-dnat.sh: %s (issue #148)\n' "$1" >&2
  exit 1
}

is_ipv4() {
  case "$1" in
    *[!0-9.]* | .* | *. | *..*) return 1 ;;
  esac
  old_ifs="${IFS}"
  IFS=.
  # shellcheck disable=SC2086 # split on the dots on purpose
  set -- $1
  IFS="${old_ifs}"
  [ "$#" -eq 4 ] || return 1
  for octet in "$@"; do
    case "${octet}" in
      0 | [1-9] | [1-9][0-9] | 1[0-9][0-9] | 2[0-4][0-9] | 25[0-5]) ;;
      *) return 1 ;;
    esac
  done
  return 0
}

# Hex groups and colons, at least two colons, at most one ::, at most eight groups of one to four digits.
is_ipv6() {
  case "$1" in
    *[!0-9A-Fa-f:]* | *:::* | *::*::* | *[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]*) return 1 ;;
    *:*:*) ;;
    *) return 1 ;;
  esac
  case "$1" in
    :[!:]* | *[!:]:) return 1 ;;
  esac
  groups="$(printf '%s' "$1" | tr -s ':' '\n' | grep -c .)"
  case "$1" in
    *::*) [ "${groups}" -le 7 ] ;;
    *) [ "${groups}" -eq 8 ] ;;
  esac
}

is_cidr() {
  address="${1%/*}"
  prefix="${1##*/}"
  [ "${address}" != "$1" ] || return 1
  case "${prefix}" in
    '' | *[!0-9]* | 0?*) return 1 ;;
  esac
  if [ "$2" = 4 ]; then
    is_ipv4 "${address}" && [ "${prefix}" -le 32 ]
  else
    is_ipv6 "${address}" && [ "${prefix}" -le 128 ]
  fi
}

require() {
  eval "value=\${$1-}"
  # shellcheck disable=SC2154 # value is set by the eval above
  [ -n "${value}" ] || fail "$1 is not set"
  case "$2" in
    ipv4) is_ipv4 "${value}" || fail "$1 is not an IPv4 address" ;;
    ipv6) is_ipv6 "${value}" || fail "$1 is not an IPv6 address" ;;
    cidr4) is_cidr "${value}" 4 || fail "$1 is not an IPv4 CIDR" ;;
    cidr6) is_cidr "${value}" 6 || fail "$1 is not an IPv6 CIDR" ;;
  esac
}

require WG_SUBNET_V4 cidr4
require WG_SUBNET_V6 cidr6
require WG_ADDRESS_V4 ipv4
require WG_ADDRESS_V6 ipv6
require TRAEFIK_WG_ADDRESS_V4 ipv4
require TRAEFIK_WG_ADDRESS_V6 ipv6
require HOST_LAN_ADDRESSES list

case "${HOST_LAN_ADDRESSES}" in
  ,* | *, | *,,*) fail 'HOST_LAN_ADDRESSES has an empty entry' ;;
esac
old_ifs="${IFS}"
IFS=,
for lan in ${HOST_LAN_ADDRESSES}; do
  is_ipv4 "${lan}" || is_ipv6 "${lan}" || fail 'HOST_LAN_ADDRESSES has an entry that is not an IPv4 or IPv6 address'
done
IFS="${old_ifs}"

# Adds a rule to table nat unless it is there already.
ensure() {
  tool="$1"
  shift
  if ! "${tool}" -t nat -C "$@" 2>/dev/null; then
    "${tool}" -t nat -A "$@"
  fi
}

IFS=,
for lan in ${HOST_LAN_ADDRESSES}; do
  IFS="${old_ifs}"
  if is_ipv4 "${lan}"; then
    tool=iptables
    traefik="${TRAEFIK_WG_ADDRESS_V4}"
    own="${WG_ADDRESS_V4}"
    subnet="${WG_SUBNET_V4}"
  else
    tool=ip6tables
    traefik="${TRAEFIK_WG_ADDRESS_V6}"
    own="${WG_ADDRESS_V6}"
    subnet="${WG_SUBNET_V6}"
  fi
  for port in 80 443; do
    ensure "${tool}" PREROUTING -i wg0 -p tcp -d "${lan}" --dport "${port}" -j DNAT --to-destination "${traefik}"
    ensure "${tool}" POSTROUTING -p tcp ! -s "${subnet}" -d "${traefik}" --dport "${port}" \
      -j SNAT --to-source "${own}"
  done
  IFS=,
done
IFS="${old_ifs}"
