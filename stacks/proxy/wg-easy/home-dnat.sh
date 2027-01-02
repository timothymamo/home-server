#!/bin/sh
# WireGuard clients to Traefik's home-only names (issue #148), run in wg-easy's network namespace at every start,
# before wg-easy's own entrypoint (stacks/proxy/compose.yaml). A client resolves a home-only name to the host's
# LAN address; without these rules its packet leaves wg-easy for the host, which DNATs it to Traefik on proxy-net
# and masquerades it to proxy-net's gateway, an address every container shares, and home-only refuses it.
#
# For each address in HOST_LAN_ADDRESSES (comma-separated, IPv4 or IPv6, no space), with iptables or ip6tables:
#   mangle PREROUTING: tcp in on wg0 to that address on port 80 or 443 is given the mark 0x148 (mask 0x148/0x148:
#                those bits alone set, the rest of the mark kept), before nat PREROUTING rewrites its destination;
#   nat PREROUTING: the same traffic is DNATed to Traefik's own address on the wg network
#                (TRAEFIK_WG_ADDRESS_V4 or _V6), so it never reaches the host;
#   nat POSTROUTING: traffic carrying the mark, to Traefik's address on that port, is SNATed to wg-easy's own
#                address on the wg network (WG_ADDRESS_V4 or _V6), the one address HOME_SUBNETS holds for the VPN.
#                The mark, not a source range, says the packet came in on wg0: nothing from another interface
#                is ever SNATed to wg-easy's address.
# And once per family, in mangle FORWARD:
#   tcp in on wg0 to Traefik's wg address on any port but 80 and 443 is dropped, and so is every other protocol,
#   so at that address a client reaches Traefik on those two ports alone (never its metrics on :8082, or its
#   dashboard). wg is the one network wg-easy shares with Traefik (issue #153), so this is Traefik's only
#   address a client reaches through wg-easy.
#   mangle FORWARD runs before filter FORWARD and sees the destination after DNAT, and wg-easy never writes to it:
#   its FORWARD ACCEPTs and its per-client firewall's jump (inserted at the top of filter FORWARD) come too late.
# And once per family, in mangle INPUT:
#   tcp in on wg0 to port 51821, wg-easy's UI, at any of wg-easy's own addresses is dropped (issue #153), so a
#   client never reaches the UI past Authelia; Traefik reaches it over the wg bridge, never through wg0. mangle
#   INPUT runs before filter INPUT, where wg-easy's PostUp appends its own ACCEPTs.
# The rules name one interface, wg0, the WireGuard interface wg-easy creates under that fixed name; never a
# Docker interface (eth0, eth1), whose order Docker does not keep. wg-easy's PostUp appends (-A) its own
# MASQUERADE and FORWARD ACCEPTs and its PostDown deletes only those (-D); it never flushes a table, so these
# rules keep their place across an interface restart.
# Each rule is checked (-C) before it is added, so a second run adds nothing. Every value is checked before any
# rule: a bad value stops the container with a message, never half the rules.
set -eu
# No pathname expansion: HOST_LAN_ADDRESSES is split on commas unquoted, and a `*` in it must stay a `*`.
set -f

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
  # grep -c prints 0 and exits 1 when there is no group (`::`); `|| true` keeps set -e from stopping the script
  # wherever is_ipv6 is called.
  groups="$(printf '%s' "$1" | tr -s ':' '\n' | grep -c . || true)"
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

# WG_SUBNET_V4/V6 are checked though no rule names them: a value the role passed wrong is a wrong deployment.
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

# The mark the mangle rule sets and the SNAT matches: 0x148 (the issue's number, three bits) under the mask 0x148.
mark=0x148/0x148

# Appends a rule to a table unless it is there already.
ensure() {
  tool="$1"
  table="$2"
  shift 2
  if ! "${tool}" -t "${table}" -C "$@" 2>/dev/null; then
    "${tool}" -t "${table}" -A "$@"
  fi
}

IFS=,
for lan in ${HOST_LAN_ADDRESSES}; do
  IFS="${old_ifs}"
  if is_ipv4 "${lan}"; then
    tool=iptables
    traefik="${TRAEFIK_WG_ADDRESS_V4}"
    own="${WG_ADDRESS_V4}"
  else
    tool=ip6tables
    traefik="${TRAEFIK_WG_ADDRESS_V6}"
    own="${WG_ADDRESS_V6}"
  fi
  for port in 80 443; do
    ensure "${tool}" mangle PREROUTING -i wg0 -p tcp -d "${lan}" --dport "${port}" \
      -j MARK --set-xmark "${mark}"
    ensure "${tool}" nat PREROUTING -i wg0 -p tcp -d "${lan}" --dport "${port}" \
      -j DNAT --to-destination "${traefik}"
    ensure "${tool}" nat POSTROUTING -p tcp -d "${traefik}" --dport "${port}" -m mark --mark "${mark}" \
      -j SNAT --to-source "${own}"
  done
  IFS=,
done
IFS="${old_ifs}"

# Clients reach Traefik's wg addresses on 80 and 443 alone, whichever address they asked for.
for family in 4 6; do
  if [ "${family}" = 4 ]; then
    tool=iptables
    traefik="${TRAEFIK_WG_ADDRESS_V4}"
  else
    tool=ip6tables
    traefik="${TRAEFIK_WG_ADDRESS_V6}"
  fi
  ensure "${tool}" mangle FORWARD -i wg0 -d "${traefik}" -p tcp -m multiport ! --dports 80,443 -j DROP
  ensure "${tool}" mangle FORWARD -i wg0 -d "${traefik}" ! -p tcp -j DROP
  # wg-easy's UI, port 51821 at any of its own addresses, is never reached from wg0 (issue #153): a client goes
  # through Traefik and Authelia like everyone else. Traefik's own request comes over the wg bridge, not wg0.
  ensure "${tool}" mangle INPUT -i wg0 -p tcp --dport 51821 -j DROP
done
