#!/usr/bin/env bash
# Tests for stacks/proxy/wg-easy/home-dnat.sh (issue #148): WireGuard clients reach home-only Traefik names
# by the host's LAN addresses. The script runs in wg-easy's network namespace and, for each address in
# HOST_LAN_ADDRESSES, adds idempotently (check with -C before adding):
#   in table mangle: PREROUTING, tcp from wg0 to the LAN address on ports 80 and
#     443, MARK --set-xmark 0x148/0x148 (or --set-mark with the mask), so the SNAT below catches only traffic
#     that came in on wg0;
#   in table nat: PREROUTING, tcp from wg0 to the IPv4 LAN address on ports 80 and 443, DNAT to
#     TRAEFIK_WG_ADDRESS_V4 on the same port; POSTROUTING, tcp to TRAEFIK_WG_ADDRESS_V4 on ports 80 and 443
#     carrying `-m mark --mark 0x148/0x148` (never a positive `-s WG_SUBNET_V4`, `-i` or `-o wg0`; a negation
#     `! -s WG_SUBNET_V4` is optional), SNAT to WG_ADDRESS_V4;
#   ip6tables the same for an IPv6 LAN address, to TRAEFIK_WG_ADDRESS_V6, SNAT to WG_ADDRESS_V6;
#   in table mangle: FORWARD appended or inserted (-A or -I, either), tcp from wg0 to Traefik's wg address NOT
#     ports 80,443 (`-m multiport ! --dports 80,443`), DROP, and the same for all non-tcp (`! -p tcp`), DROP, so
#     VPN clients reach Traefik's wg address on 80 and 443 only, never metrics :8082 or any other port; no rule
#     is added to the filter table's FORWARD (where wg-easy's per-client firewall inserts its own jump at the top);
#   issue #153: one DROP rule per family (iptables and ip6tables) for tcp from wg0 to wg-easy's own address (or
#     with no -d, which covers it) on port 51821, so a VPN client cannot reach wg-easy's UI on the wg network past
#     Authelia, while Traefik's request over the wg bridge (never -i wg0) still reaches it. The rule must be in a
#     table/chain that sees locally-delivered traffic: INPUT in filter or mangle, or PREROUTING in mangle or raw.
#     No added rule may drop port 51821 on any interface other than wg0 (no -i, -i eth0, or ! -i wg0).
# The real firewall is never touched: stub iptables and ip6tables first on PATH log their arguments and answer
# -C from the rules already added. The script must exit non-zero with a message on stderr when a required
# variable is missing or an address is not an address, before running any firewall command.
#
# Usage: .github/scripts/tests/wg-home-dnat-test.sh
# Prints one line per case (PASS <name> or FAIL <name>: <why>) and exits non-zero when any case fails.
set -euo pipefail
export LC_ALL=C

test_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${test_dir}/../../.." && pwd)"
script="${repo_root}/stacks/proxy/wg-easy/home-dnat.sh"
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

stub_dir="${work}/bin"
calls_log="${work}/calls.log"
applied_log="${work}/applied.log"
mkdir -p "${stub_dir}"
: > "${calls_log}"
: > "${applied_log}"

write_stub() {
  local name="$1" path="${stub_dir}/$1"
  cat > "${path}" <<'STUB'
#!/usr/bin/env bash
set -u
bin="${0##*/}"
log="${STUB_CALLS:?}"
applied="${STUB_APPLIED:?}"
{
  printf '%s' "${bin}"
  for arg in "$@"; do printf '\t%s' "${arg}"; done
  printf '\n'
} >> "${log}"
is_check=0
is_add=0
for arg in "$@"; do
  case "${arg}" in
    -C|--check) is_check=1 ;;
    -A|--append|-I|--insert) is_add=1 ;;
  esac
done
normalize() {
  local out=() arg
  for arg in "$@"; do
    case "${arg}" in
      -C|--check|-A|--append|-I|--insert) out+=("-A") ;;
      *) out+=("${arg}") ;;
    esac
  done
  {
    printf '%s' "${bin}"
    for arg in "${out[@]}"; do printf '\t%s' "${arg}"; done
    printf '\n'
  }
}
if [ "${is_check}" -eq 1 ]; then
  key="$(normalize "$@")"
  if [ -f "${applied}" ] && grep -Fxq -- "${key}" "${applied}"; then
    exit 0
  fi
  exit 1
fi
if [ "${is_add}" -eq 1 ]; then
  normalize "$@" >> "${applied}"
fi
exit 0
STUB
  chmod 0755 "${path}"
}

write_stub iptables
write_stub ip6tables

run_rc=0
run_out=''
run_err=''
run_cwd="${work}"
run_dnat() {
  local name="$1"
  shift
  local out_file="${work}/${name}.out"
  local err_file="${work}/${name}.err"
  local assignment
  run_rc=0
  if (
    unset HOST_LAN_ADDRESSES WG_SUBNET_V4 WG_SUBNET_V6 WG_ADDRESS_V4 WG_ADDRESS_V6 \
      TRAEFIK_WG_ADDRESS_V4 TRAEFIK_WG_ADDRESS_V6
    for assignment in "$@"; do
      case "${assignment}" in
        HOST_LAN_ADDRESSES=*) export HOST_LAN_ADDRESSES="${assignment#HOST_LAN_ADDRESSES=}" ;;
        WG_SUBNET_V4=*) export WG_SUBNET_V4="${assignment#WG_SUBNET_V4=}" ;;
        WG_SUBNET_V6=*) export WG_SUBNET_V6="${assignment#WG_SUBNET_V6=}" ;;
        WG_ADDRESS_V4=*) export WG_ADDRESS_V4="${assignment#WG_ADDRESS_V4=}" ;;
        WG_ADDRESS_V6=*) export WG_ADDRESS_V6="${assignment#WG_ADDRESS_V6=}" ;;
        TRAEFIK_WG_ADDRESS_V4=*)
          export TRAEFIK_WG_ADDRESS_V4="${assignment#TRAEFIK_WG_ADDRESS_V4=}"
          ;;
        TRAEFIK_WG_ADDRESS_V6=*)
          export TRAEFIK_WG_ADDRESS_V6="${assignment#TRAEFIK_WG_ADDRESS_V6=}"
          ;;
      esac
    done
    export PATH="${stub_dir}:${PATH}"
    export STUB_CALLS="${calls_log}" STUB_APPLIED="${applied_log}"
    cd "${run_cwd}"
    bash "${script}" >"${out_file}" 2>"${err_file}"
  ); then
    run_rc=0
  else
    run_rc=$?
  fi
  run_out="$(cat "${out_file}")"
  run_err="$(cat "${err_file}")"
}

# The logged rule arguments (tab-separated fields) of the current line.
rule_args=()
load_rule_line() {
  IFS=$'\t' read -r -a rule_args <<< "$1"
}

line_is_add() {
  local arg
  for arg in "${rule_args[@]}"; do
    case "${arg}" in
      -A|--append|-I|--insert) return 0 ;;
    esac
  done
  return 1
}

has_arg() {
  local needle="$1" arg
  for arg in "${rule_args[@]}"; do
    [ "${arg}" = "${needle}" ] && return 0
  done
  return 1
}

has_pair() {
  local key="$1" value="$2" i
  for ((i = 1; i < ${#rule_args[@]}; i++)); do
    if [ "${rule_args[$i]}" = "${key}" ] && [ $((i + 1)) -lt ${#rule_args[@]} ] \
      && [ "${rule_args[$((i + 1))]}" = "${value}" ]; then
      return 0
    fi
  done
  return 1
}

pair_result=''
pair_value() {
  local key="$1" i
  pair_result=''
  for ((i = 1; i < ${#rule_args[@]}; i++)); do
    if [ "${rule_args[$i]}" = "${key}" ] && [ $((i + 1)) -lt ${#rule_args[@]} ]; then
      pair_result="${rule_args[$((i + 1))]}"
      return 0
    fi
  done
  return 1
}

has_chain() {
  local chain="$1" i
  for ((i = 1; i + 1 < ${#rule_args[@]}; i++)); do
    case "${rule_args[$i]}" in
      -A|-I|--append|--insert)
        [ "${rule_args[$((i + 1))]}" = "${chain}" ] && return 0
        ;;
    esac
  done
  return 1
}

has_table_nat() {
  has_pair -t nat || has_pair --table nat
}

has_table_mangle() {
  has_pair -t mangle || has_pair --table mangle
}

has_table_raw() {
  has_pair -t raw || has_pair --table raw
}

# The rule is in a table and chain that see locally-delivered traffic: INPUT in filter or mangle, or PREROUTING
# in mangle or raw. (The filter table is iptables' default and has_table_filter treats no -t option as filter.)
chain_sees_local_delivery() {
  if has_chain INPUT && { has_table_filter || has_table_mangle; }; then
    return 0
  fi
  if has_chain PREROUTING && { has_table_mangle || has_table_raw; }; then
    return 0
  fi
  return 1
}

# True when the rule's one or more -i/--in-interface options all name wg0 and none is negated.
interface_is_wg0_only() {
  local arg value found=0 i
  for ((i = 1; i < ${#rule_args[@]}; i++)); do
    arg="${rule_args[$i]}"
    case "${arg}" in
      -i|--in-interface)
        found=1
        value="${rule_args[$((i + 1))]:-}"
        [ "${rule_args[$((i - 1))]:-}" != "!" ] || return 1
        [ "${rule_args[$((i + 2))]:-}" != "!" ] || return 1
        [ "${value}" = "wg0" ] || return 1
        i=$((i + 1))
        ;;
      -i=*|--in-interface=*)
        found=1
        [ "${arg#*=}" = "wg0" ] || return 1
        ;;
    esac
  done
  [ "${found}" -eq 1 ]
}

# True when the rule has no -d/--destination option (it covers wg-easy's own address) or every destination it
# names is wg-easy's own address (with or without its /32 or /128 suffix), none negated.
destination_targets_own_or_absent() {
  local own="$1" suffix="$2" arg value i
  for ((i = 1; i < ${#rule_args[@]}; i++)); do
    arg="${rule_args[$i]}"
    case "${arg}" in
      -d|--destination)
        value="${rule_args[$((i + 1))]:-}"
        [ "${rule_args[$((i - 1))]:-}" != "!" ] || return 1
        [ "${rule_args[$((i + 2))]:-}" != "!" ] || return 1
        if [ "${value}" != "${own}" ] && [ "${value}" != "${own}/${suffix}" ]; then
          return 1
        fi
        i=$((i + 1))
        ;;
      -d=*|--destination=*)
        value="${arg#*=}"
        if [ "${value}" != "${own}" ] && [ "${value}" != "${own}/${suffix}" ]; then
          return 1
        fi
        ;;
    esac
  done
  return 0
}

has_table_option() {
  local arg
  for arg in "${rule_args[@]}"; do
    case "${arg}" in
      -t|--table|-t=*|--table=*) return 0 ;;
    esac
  done
  return 1
}

# The filter table is iptables' default: a rule with no -t option is in it too.
has_table_filter() {
  if has_pair -t filter || has_pair --table filter; then
    return 0
  fi
  if has_table_option; then
    return 1
  fi
  return 0
}

has_protocol_tcp() {
  has_pair -p tcp || has_pair --protocol tcp || has_arg --protocol=tcp || has_arg -p=tcp
}

# True for `-p <wanted>` (and the long option) not preceded or followed by `!`.
protocol_is_positive() {
  local wanted="$1" i
  for ((i = 1; i + 1 < ${#rule_args[@]}; i++)); do
    case "${rule_args[$i]}" in
      -p|--protocol)
        if [ "${rule_args[$((i + 1))]:-}" = "${wanted}" ] \
          && [ "${rule_args[$((i - 1))]:-}" != "!" ] \
          && [ "${rule_args[$((i + 2))]:-}" != "!" ]; then
          return 0
        fi
        ;;
    esac
  done
  return 1
}

# True for `! -p tcp` or `-p ! tcp` (and the long option).
protocol_is_negated_tcp() {
  local i
  for ((i = 1; i + 1 < ${#rule_args[@]}; i++)); do
    case "${rule_args[$i]}" in
      -p|--protocol)
        if [ "${rule_args[$((i + 1))]:-}" = "tcp" ] \
          && [ "${rule_args[$((i - 1))]:-}" = "!" ]; then
          return 0
        fi
        if [ "${rule_args[$((i + 1))]:-}" = "!" ] \
          && [ "${rule_args[$((i + 2))]:-}" = "tcp" ]; then
          return 0
        fi
        ;;
    esac
  done
  return 1
}

# True when the rule loads the named match module: `-m <module>` or `--match <module>`.
has_match_module() {
  local wanted="$1" i
  for ((i = 1; i < ${#rule_args[@]}; i++)); do
    case "${rule_args[$i]}" in
      -m|--match)
        [ "${rule_args[$((i + 1))]:-}" = "${wanted}" ] && return 0
        ;;
      -m=*|--match=*)
        [ "${rule_args[$i]#*=}" = "${wanted}" ] && return 0
        ;;
    esac
  done
  return 1
}

# True for `-m mark --mark 0x148/0x148`, the mark the mangle PREROUTING rule sets.
has_mark_148() {
  has_match_module mark || return 1
  has_pair --mark 0x148/0x148 || has_arg --mark=0x148/0x148
}

# True for `--set-xmark 0x148/0x148` or `--set-mark 0x148/0x148` (the masked form of either).
mark_set_matches() {
  local key arg
  for key in --set-xmark --set-mark; do
    if pair_value "${key}" && [ "${pair_result}" = '0x148/0x148' ]; then
      return 0
    fi
  done
  for arg in "${rule_args[@]}"; do
    case "${arg}" in
      --set-xmark=0x148/0x148|--set-mark=0x148/0x148) return 0 ;;
    esac
  done
  return 1
}

ports_are_80_and_443() {
  local value="$1" token has80=0 has443=0
  local -a tokens=()
  IFS=',' read -r -a tokens <<< "${value}"
  [ "${#tokens[@]}" -eq 2 ] || return 1
  for token in "${tokens[@]}"; do
    case "${token}" in
      80) has80=1 ;;
      443) has443=1 ;;
      *) return 1 ;;
    esac
  done
  [ "${has80}" -eq 1 ] && [ "${has443}" -eq 1 ]
}

# True for the negated multiport destination-port match `! --dports 80,443` (either position of the `!`).
has_negated_dports_80_and_443() {
  local i
  for ((i = 1; i + 1 < ${#rule_args[@]}; i++)); do
    case "${rule_args[$i]}" in
      --dports|--destination-ports)
        if ports_are_80_and_443 "${rule_args[$((i + 1))]:-}" \
          && [ "${rule_args[$((i - 1))]:-}" = "!" ]; then
          return 0
        fi
        if [ "${rule_args[$((i + 1))]:-}" = "!" ] \
          && ports_are_80_and_443 "${rule_args[$((i + 2))]:-}"; then
          return 0
        fi
        ;;
    esac
  done
  return 1
}

# True for a source match that is not negated: `-s <value>` without a `!` before the option or the value.
has_positive_source() {
  local value="$1" i
  for ((i = 1; i + 1 < ${#rule_args[@]}; i++)); do
    case "${rule_args[$i]}" in
      -s|--source)
        if [ "${rule_args[$((i + 1))]}" = "${value}" ] \
          && [ "${rule_args[$((i - 1))]:-}" != "!" ] \
          && [ "${rule_args[$((i + 2))]:-}" != "!" ]; then
          return 0
        fi
        ;;
    esac
  done
  return 1
}

# True for a negated source match: `! -s <value>` or `-s ! <value>` (and the long option).
has_negated_source() {
  local value="$1" i
  for ((i = 1; i + 2 < ${#rule_args[@]}; i++)); do
    case "${rule_args[$i]}" in
      -s|--source)
        if [ "${rule_args[$((i + 1))]}" = "${value}" ] \
          && [ "${rule_args[$((i - 1))]:-}" = "!" ]; then
          return 0
        fi
        if [ "${rule_args[$((i + 1))]}" = "!" ] \
          && [ "${rule_args[$((i + 2))]:-}" = "${value}" ]; then
          return 0
        fi
        ;;
    esac
  done
  return 1
}

# True for `-m conntrack --ctstate DNAT` (DNAT anywhere in the comma-separated state list).
has_conntrack_dnat() {
  local have_match=0 i state token
  local -a states=()
  for ((i = 1; i < ${#rule_args[@]}; i++)); do
    case "${rule_args[$i]}" in
      -m|--match)
        if [ "${rule_args[$((i + 1))]:-}" = "conntrack" ]; then have_match=1; fi
        ;;
    esac
  done
  [ "${have_match}" -eq 1 ] || return 1
  for ((i = 1; i + 1 < ${#rule_args[@]}; i++)); do
    case "${rule_args[$i]}" in
      --ctstate|--state)
        state="${rule_args[$((i + 1))]}"
        IFS=',' read -r -a states <<< "${state}"
        for token in "${states[@]}"; do
          [ "${token}" = DNAT ] && return 0
        done
        ;;
    esac
  done
  return 1
}

has_any_in_interface() {
  local arg
  for arg in "${rule_args[@]}"; do
    case "${arg}" in
      -i|--in-interface) return 0 ;;
      -i=*|--in-interface=*) return 0 ;;
    esac
  done
  return 1
}

has_destination() {
  local value="$1" suffix="$2"
  has_pair -d "${value}" || has_pair --destination "${value}" \
    || has_pair -d "${value}/${suffix}" || has_pair --destination "${value}/${suffix}"
}

has_dport() {
  local wanted="$1" i val token
  local -a tokens=()
  for ((i = 1; i < ${#rule_args[@]}; i++)); do
    case "${rule_args[$i]}" in
      --dport|--destination-port)
        val="${rule_args[$((i + 1))]:-}"
        [ "${val}" = "${wanted}" ] && return 0
        ;;
      --dports|--destination-ports|--ports)
        val="${rule_args[$((i + 1))]:-}"
        IFS=',' read -r -a tokens <<< "${val}"
        for token in "${tokens[@]}"; do
          [ "${token}" = "${wanted}" ] && return 0
        done
        ;;
    esac
  done
  return 1
}

jump_matches() {
  has_pair -j "$1" || has_pair --jump "$1"
}

dnat_to_matches() {
  local target_addr="$1" port="$2" value
  if pair_value --to-destination; then
    value="${pair_result}"
  elif pair_value --to-dest; then
    value="${pair_result}"
  elif pair_value --to; then
    value="${pair_result}"
  else
    return 1
  fi
  case "${value}" in
    "${target_addr}" | "${target_addr}:${port}" | "[${target_addr}]:${port}" | "[${target_addr}]")
      return 0
      ;;
  esac
  return 1
}

snat_to_matches() {
  local target_addr="$1" value
  if pair_value --to-source; then
    value="${pair_result}"
  elif pair_value --to-src; then
    value="${pair_result}"
  elif pair_value --to; then
    value="${pair_result}"
  else
    return 1
  fi
  [ "${value}" = "${target_addr}" ]
}

matches_dnat_rule() {
  local bin="$1" lan="$2" port="$3" target_addr="$4" family="$5" suffix
  if [ "${family}" = 4 ]; then suffix=32; else suffix=128; fi
  [ "${rule_args[0]}" = "${bin}" ] || return 1
  line_is_add || return 1
  has_table_nat || return 1
  has_chain PREROUTING || return 1
  has_pair -i wg0 || has_pair --in-interface wg0 || return 1
  has_protocol_tcp || return 1
  has_destination "${lan}" "${suffix}" || return 1
  has_dport "${port}" || return 1
  jump_matches DNAT || return 1
  dnat_to_matches "${target_addr}" "${port}"
}

matches_snat_rule() {
  local bin="$1" wg_subnet="$2" target_addr="$3" port="$4" snat_addr="$5" family="$6" suffix
  if [ "${family}" = 4 ]; then suffix=32; else suffix=128; fi
  [ "${rule_args[0]}" = "${bin}" ] || return 1
  line_is_add || return 1
  has_table_nat || return 1
  has_chain POSTROUTING || return 1
  has_protocol_tcp || return 1
  has_destination "${target_addr}" "${suffix}" || return 1
  has_dport "${port}" || return 1
  jump_matches SNAT || return 1
  snat_to_matches "${snat_addr}" || return 1
  has_mark_148 || return 1
  # A POSTROUTING rule matches the clients' DNATed traffic, not the wg network's own traffic: a positive
  # -s <WG_SUBNET> never matches a client, -i is invalid in POSTROUTING and -o wg0 names the wrong interface.
  # With the mangle mark `! -s <WG_SUBNET>` is optional (a rule with or without it matches).
  if has_positive_source "${wg_subnet}" || has_any_in_interface \
    || has_pair -o wg0 || has_pair --out-interface wg0; then
    return 1
  fi
  return 0
}

# A mangle PREROUTING rule marking tcp from wg0 to the LAN address on a port, so the POSTROUTING SNAT catches
# only traffic that came in on wg0. A MARK rule whose destination is Traefik's wg address never matches pre-DNAT
# traffic, so it does not count.
matches_mark_rule() {
  local bin="$1" lan="$2" port="$3" family="$4" suffix
  if [ "${family}" = 4 ]; then suffix=32; else suffix=128; fi
  [ "${rule_args[0]}" = "${bin}" ] || return 1
  line_is_add || return 1
  has_table_mangle || return 1
  has_chain PREROUTING || return 1
  has_pair -i wg0 || has_pair --in-interface wg0 || return 1
  protocol_is_positive tcp || return 1
  has_destination "${lan}" "${suffix}" || return 1
  has_dport "${port}" || return 1
  jump_matches MARK || return 1
  mark_set_matches
}

# A mangle FORWARD rule from wg0 to Traefik's wg address that drops a protocol class: the tcp rule drops
# everything but ports 80 and 443 (`-m multiport ! --dports 80,443`), and the non-tcp rule drops all non-tcp
# (`! -p tcp`). The rule may be appended or inserted.
matches_drop_rule() {
  local kind="$1" bin="$2" target_addr="$3" family="$4" suffix
  if [ "${family}" = 4 ]; then suffix=32; else suffix=128; fi
  [ "${rule_args[0]}" = "${bin}" ] || return 1
  line_is_add || return 1
  has_table_mangle || return 1
  has_chain FORWARD || return 1
  has_pair -i wg0 || has_pair --in-interface wg0 || return 1
  has_destination "${target_addr}" "${suffix}" || return 1
  jump_matches DROP || return 1
  case "${kind}" in
    tcp)
      protocol_is_positive tcp || return 1
      has_match_module multiport || return 1
      has_negated_dports_80_and_443 || return 1
      ;;
    nontcp)
      protocol_is_negated_tcp || return 1
      ;;
  esac
}

# Issue #153: a DROP of tcp from wg0 to wg-easy's own address (or every destination) on port 51821, in a chain
# that sees locally delivered traffic, so a VPN client cannot reach wg-easy's UI; traffic to 51821 from Traefik
# arrives on the wg bridge, not wg0, and is not matched.
matches_ui_drop_rule() {
  local bin="$1" own="$2" family="$3" suffix
  if [ "${family}" = 4 ]; then suffix=32; else suffix=128; fi
  [ "${rule_args[0]}" = "${bin}" ] || return 1
  line_is_add || return 1
  chain_sees_local_delivery || return 1
  interface_is_wg0_only || return 1
  protocol_is_positive tcp || return 1
  has_dport 51821 || return 1
  jump_matches DROP || return 1
  destination_targets_own_or_absent "${own}" "${suffix}"
}

# True when any added rule in iptables or ip6tables drops port 51821 on an interface other than wg0 alone (no -i
# option, -i eth0, or a negated ! -i wg0): such a rule would also drop Traefik's request from the wg bridge or
# other traffic on 51821.
find_foreign_ui_drop() {
  local line
  while IFS= read -r line; do
    [ -n "${line}" ] || continue
    load_rule_line "${line}"
    if line_is_add && jump_matches DROP && has_dport 51821; then
      if ! interface_is_wg0_only; then
        return 0
      fi
    fi
  done < "${calls_log}"
  return 1
}

# True when an added rule is in the filter table's FORWARD chain (no -t option means filter too).
find_filter_forward_add() {
  local line
  while IFS= read -r line; do
    [ -n "${line}" ] || continue
    load_rule_line "${line}"
    if line_is_add && has_table_filter && has_chain FORWARD; then
      return 0
    fi
  done < "${calls_log}"
  return 1
}

find_rule() {
  local mode="$1"
  shift
  local line
  while IFS= read -r line; do
    [ -n "${line}" ] || continue
    load_rule_line "${line}"
    case "${mode}" in
      dnat) matches_dnat_rule "$@" && return 0 ;;
      snat) matches_snat_rule "$@" && return 0 ;;
      mark) matches_mark_rule "$@" && return 0 ;;
      drop-tcp) matches_drop_rule tcp "$@" && return 0 ;;
      drop-nontcp) matches_drop_rule nontcp "$@" && return 0 ;;
      ui-drop) matches_ui_drop_rule "$@" && return 0 ;;
    esac
  done < "${calls_log}"
  return 1
}

# Counts every rule the script added, whether appended (-A) or inserted (-I): a second run that re-inserts a
# rule adds to the count and fails.
add_rule_count() {
  local line count=0
  while IFS= read -r line; do
    [ -n "${line}" ] || continue
    load_rule_line "${line}"
    if line_is_add; then count=$((count + 1)); fi
  done < "${calls_log}"
  printf '%s\n' "${count}"
}

reset_logs() {
  : > "${calls_log}"
  : > "${applied_log}"
}

main_args=(
  "HOST_LAN_ADDRESSES=192.0.2.10,192.0.2.11,2001:db8:1::10"
  "WG_SUBNET_V4=203.0.113.0/24"
  "WG_SUBNET_V6=2001:db8::/64"
  "WG_ADDRESS_V4=203.0.113.42"
  "WG_ADDRESS_V6=2001:db8::2a"
  "TRAEFIK_WG_ADDRESS_V4=203.0.113.43"
  "TRAEFIK_WG_ADDRESS_V6=2001:db8::2b"
)

reset_logs
run_dnat main "${main_args[@]}"
if [ "${run_rc}" -eq 0 ]; then
  record main-exit-zero 1
else
  record main-exit-zero 0 "expected exit 0, got ${run_rc}: ${run_out} ${run_err}"
fi

missing=''
for lan in 192.0.2.10 192.0.2.11; do
  for port in 80 443; do
    if ! find_rule dnat iptables "${lan}" "${port}" 203.0.113.43 4; then
      missing="${missing} iptables PREROUTING DNAT ${lan}:${port}->203.0.113.43:${port};"
    fi
  done
done
if [ -z "${missing}" ]; then
  record main-v4-dnat 1
else
  record main-v4-dnat 0 "missing rules:${missing}"
fi

missing=''
for lan in 192.0.2.10 192.0.2.11; do
  for port in 80 443; do
    if ! find_rule snat iptables 203.0.113.0/24 203.0.113.43 "${port}" 203.0.113.42 4; then
      missing="${missing} iptables POSTROUTING SNAT to 203.0.113.43:${port} from wg0 clients -> 203.0.113.42;"
    fi
  done
  if find_rule dnat ip6tables "${lan}" 80 2001:db8::2b 4; then
    missing="${missing} ip6tables DNAT rule for IPv4 address ${lan};"
  fi
done
if [ -z "${missing}" ]; then
  record main-v4-snat 1
else
  record main-v4-snat 0 "problems:${missing}"
fi

missing=''
for lan in 192.0.2.10 192.0.2.11; do
  for port in 80 443; do
    if ! find_rule mark iptables "${lan}" "${port}" 4; then
      missing="${missing} iptables mangle PREROUTING MARK 0x148/0x148 for ${lan}:${port};"
    fi
  done
done
for port in 80 443; do
  if ! find_rule mark ip6tables 2001:db8:1::10 "${port}" 6; then
    missing="${missing} ip6tables mangle PREROUTING MARK 0x148/0x148 for 2001:db8:1::10:${port};"
  fi
done
if [ -z "${missing}" ]; then
  record main-mangle-mark 1
else
  record main-mangle-mark 0 "missing rules:${missing}"
fi

missing=''
if ! find_rule drop-tcp iptables 203.0.113.43 4; then
  missing="${missing} iptables mangle FORWARD DROP tcp other than 80,443 -> 203.0.113.43;"
fi
if ! find_rule drop-nontcp iptables 203.0.113.43 4; then
  missing="${missing} iptables mangle FORWARD DROP non-tcp (! -p tcp) -> 203.0.113.43;"
fi
if ! find_rule drop-tcp ip6tables 2001:db8::2b 6; then
  missing="${missing} ip6tables mangle FORWARD DROP tcp other than 80,443 -> 2001:db8::2b;"
fi
if ! find_rule drop-nontcp ip6tables 2001:db8::2b 6; then
  missing="${missing} ip6tables mangle FORWARD DROP non-tcp (! -p tcp) -> 2001:db8::2b;"
fi
if find_filter_forward_add; then
  missing="${missing} a rule was added to the filter table's FORWARD;"
fi
if [ -z "${missing}" ]; then
  record main-forward-drop 1
else
  record main-forward-drop 0 "missing rules:${missing}"
fi

missing=''
if ! find_rule ui-drop iptables 203.0.113.42 4; then
  missing="${missing} iptables DROP tcp from wg0 to wg-easy (203.0.113.42) on port 51821 in a locally-delivered"
  missing="${missing} chain (filter/mangle INPUT or mangle/raw PREROUTING);"
fi
if ! find_rule ui-drop ip6tables 2001:db8::2a 6; then
  missing="${missing} ip6tables DROP tcp from wg0 to wg-easy (2001:db8::2a) on port 51821 in a locally-delivered"
  missing="${missing} chain (filter/mangle INPUT or mangle/raw PREROUTING);"
fi
if find_foreign_ui_drop; then
  missing="${missing} a rule drops port 51821 on an interface other than wg0;"
fi
if [ -z "${missing}" ]; then
  record main-wg-easy-ui-drop 1
else
  record main-wg-easy-ui-drop 0 "problems:${missing}"
fi

missing=''
for port in 80 443; do
  if ! find_rule dnat ip6tables 2001:db8:1::10 "${port}" 2001:db8::2b 6; then
    missing="${missing} ip6tables PREROUTING DNAT 2001:db8:1::10:${port}->2001:db8::2b:${port};"
  fi
  if ! find_rule snat ip6tables 2001:db8::/64 2001:db8::2b "${port}" 2001:db8::2a 6; then
    missing="${missing} ip6tables POSTROUTING SNAT to 2001:db8::2b:${port} from wg0 clients -> 2001:db8::2a;"
  fi
done
if find_rule dnat iptables 2001:db8:1::10 80 203.0.113.43 6; then
  missing="${missing} iptables DNAT rule for IPv6 address 2001:db8:1::10;"
fi
if [ -z "${missing}" ]; then
  record main-v6-rules 1
else
  record main-v6-rules 0 "problems:${missing}"
fi

first_adds="$(add_rule_count)"
: > "${calls_log}"
run_dnat main-second "${main_args[@]}"
second_adds="$(add_rule_count)"
if [ "${run_rc}" -ne 0 ]; then
  record second-run-adds-nothing 0 "expected exit 0, got ${run_rc}: ${run_out} ${run_err}"
elif [ "${first_adds}" -eq 0 ]; then
  record second-run-adds-nothing 0 "the first run added no rules"
elif [ "${second_adds}" -ne 0 ]; then
  record second-run-adds-nothing 0 "the second run added ${second_adds} rule(s) after the first added ${first_adds}"
else
  record second-run-adds-nothing 1
fi

# `::` in an IPv6 value: the all-zero subnet and address are valid, and the script must handle them with a
# message rather than aborting silently when its v6 check counts groups.
reset_logs
run_dnat v6-unspecified-subnet \
  "HOST_LAN_ADDRESSES=2001:db8:1::10" \
  "WG_SUBNET_V4=203.0.113.0/24" \
  "WG_SUBNET_V6=::/64" \
  "WG_ADDRESS_V4=203.0.113.42" \
  "WG_ADDRESS_V6=::2a" \
  "TRAEFIK_WG_ADDRESS_V4=203.0.113.43" \
  "TRAEFIK_WG_ADDRESS_V6=::2b"
if [ "${run_rc}" -ne 0 ]; then
  record v6-unspecified-subnet-accepted 0 "expected exit 0, got ${run_rc}: ${run_out} ${run_err}"
elif [ "$(add_rule_count)" -eq 0 ]; then
  record v6-unspecified-subnet-accepted 0 "accepted but added no rules"
elif ! find_rule dnat ip6tables 2001:db8:1::10 80 '::2b' 6; then
  record v6-unspecified-subnet-accepted 0 "missing ip6tables DNAT 2001:db8:1::10:80 -> [::2b]:80"
else
  record v6-unspecified-subnet-accepted 1
fi

reset_logs
run_dnat host-lan-unspecified-v6 \
  "HOST_LAN_ADDRESSES=::" \
  "WG_SUBNET_V4=203.0.113.0/24" \
  "WG_SUBNET_V6=2001:db8::/64" \
  "WG_ADDRESS_V4=203.0.113.42" \
  "WG_ADDRESS_V6=2001:db8::2a" \
  "TRAEFIK_WG_ADDRESS_V4=203.0.113.43" \
  "TRAEFIK_WG_ADDRESS_V6=2001:db8::2b"
if [ "${run_rc}" -eq 0 ]; then
  if [ "$(add_rule_count)" -gt 0 ]; then
    record host-lan-unspecified-v6 1
  else
    record host-lan-unspecified-v6 0 "accepted but added no rules"
  fi
elif [ -n "${run_err}" ]; then
  record host-lan-unspecified-v6 1
else
  record host-lan-unspecified-v6 0 "refused with no message on stderr (stdout: ${run_out})"
fi

# Invalid or missing configuration exits non-zero with a message on stderr before any firewall call.
expect_invalid() {
  local name="$1"
  shift
  if [ ! -f "${script}" ]; then
    record "${name}" 0 "stacks/proxy/wg-easy/home-dnat.sh does not exist"
    return
  fi
  reset_logs
  run_dnat "${name}" "$@"
  if [ "${run_rc}" -eq 0 ]; then
    record "${name}" 0 "expected a non-zero exit, got 0: ${run_out} ${run_err}"
  elif [ -z "${run_err}" ]; then
    record "${name}" 0 "expected a message on stderr, got none (stdout: ${run_out})"
  elif [ -s "${calls_log}" ]; then
    record "${name}" 0 "ran a firewall command before refusing: $(head -n 1 "${calls_log}")"
  else
    record "${name}" 1
  fi
}

expect_invalid missing-host-lan-addresses \
  "WG_SUBNET_V4=203.0.113.0/24" "WG_SUBNET_V6=2001:db8::/64" \
  "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a" \
  "TRAEFIK_WG_ADDRESS_V4=203.0.113.43" "TRAEFIK_WG_ADDRESS_V6=2001:db8::2b"
expect_invalid empty-host-lan-addresses \
  "HOST_LAN_ADDRESSES=" "WG_SUBNET_V4=203.0.113.0/24" "WG_SUBNET_V6=2001:db8::/64" \
  "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a" \
  "TRAEFIK_WG_ADDRESS_V4=203.0.113.43" "TRAEFIK_WG_ADDRESS_V6=2001:db8::2b"
expect_invalid missing-traefik-wg-address-v4 \
  "HOST_LAN_ADDRESSES=192.0.2.10" "WG_SUBNET_V4=203.0.113.0/24" "WG_SUBNET_V6=2001:db8::/64" \
  "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a" \
  "TRAEFIK_WG_ADDRESS_V6=2001:db8::2b"
expect_invalid missing-traefik-wg-address-v6 \
  "HOST_LAN_ADDRESSES=192.0.2.10" "WG_SUBNET_V4=203.0.113.0/24" "WG_SUBNET_V6=2001:db8::/64" \
  "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a" \
  "TRAEFIK_WG_ADDRESS_V4=203.0.113.43"
expect_invalid bad-host-lan-address \
  "HOST_LAN_ADDRESSES=192.0.2.10,not-an-address" "WG_SUBNET_V4=203.0.113.0/24" \
  "WG_SUBNET_V6=2001:db8::/64" "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a" \
  "TRAEFIK_WG_ADDRESS_V4=203.0.113.43" "TRAEFIK_WG_ADDRESS_V6=2001:db8::2b"
expect_invalid bad-host-lan-address-v6 \
  "HOST_LAN_ADDRESSES=2001:db8::zzzz" "WG_SUBNET_V4=203.0.113.0/24" \
  "WG_SUBNET_V6=2001:db8::/64" "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a" \
  "TRAEFIK_WG_ADDRESS_V4=203.0.113.43" "TRAEFIK_WG_ADDRESS_V6=2001:db8::2b"
expect_invalid missing-wg-subnet-v4 \
  "HOST_LAN_ADDRESSES=192.0.2.10" "WG_SUBNET_V6=2001:db8::/64" \
  "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a" \
  "TRAEFIK_WG_ADDRESS_V4=203.0.113.43" "TRAEFIK_WG_ADDRESS_V6=2001:db8::2b"
expect_invalid bad-wg-subnet-v4 \
  "HOST_LAN_ADDRESSES=192.0.2.10" "WG_SUBNET_V4=203.0.113.0/33" \
  "WG_SUBNET_V6=2001:db8::/64" "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a" \
  "TRAEFIK_WG_ADDRESS_V4=203.0.113.43" "TRAEFIK_WG_ADDRESS_V6=2001:db8::2b"
expect_invalid bad-wg-subnet-v6 \
  "HOST_LAN_ADDRESSES=192.0.2.10" "WG_SUBNET_V4=203.0.113.0/24" \
  "WG_SUBNET_V6=2001:db8::/129" "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a" \
  "TRAEFIK_WG_ADDRESS_V4=203.0.113.43" "TRAEFIK_WG_ADDRESS_V6=2001:db8::2b"
expect_invalid bad-traefik-wg-address-v4 \
  "HOST_LAN_ADDRESSES=192.0.2.10" "WG_SUBNET_V4=203.0.113.0/24" "WG_SUBNET_V6=2001:db8::/64" \
  "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a" \
  "TRAEFIK_WG_ADDRESS_V4=999.0.0.1" "TRAEFIK_WG_ADDRESS_V6=2001:db8::2b"
expect_invalid bad-wg-address-v6 \
  "HOST_LAN_ADDRESSES=192.0.2.10" "WG_SUBNET_V4=203.0.113.0/24" "WG_SUBNET_V6=2001:db8::/64" \
  "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::zzzz" \
  "TRAEFIK_WG_ADDRESS_V4=203.0.113.43" "TRAEFIK_WG_ADDRESS_V6=2001:db8::2b"
expect_invalid leading-empty-host-lan-addresses \
  "HOST_LAN_ADDRESSES=,192.0.2.10" "WG_SUBNET_V4=203.0.113.0/24" \
  "WG_SUBNET_V6=2001:db8::/64" "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a" \
  "TRAEFIK_WG_ADDRESS_V4=203.0.113.43" "TRAEFIK_WG_ADDRESS_V6=2001:db8::2b"
expect_invalid trailing-empty-host-lan-addresses \
  "HOST_LAN_ADDRESSES=192.0.2.10," "WG_SUBNET_V4=203.0.113.0/24" \
  "WG_SUBNET_V6=2001:db8::/64" "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a" \
  "TRAEFIK_WG_ADDRESS_V4=203.0.113.43" "TRAEFIK_WG_ADDRESS_V6=2001:db8::2b"
expect_invalid middle-empty-host-lan-addresses \
  "HOST_LAN_ADDRESSES=192.0.2.10,,192.0.2.11" "WG_SUBNET_V4=203.0.113.0/24" \
  "WG_SUBNET_V6=2001:db8::/64" "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a" \
  "TRAEFIK_WG_ADDRESS_V4=203.0.113.43" "TRAEFIK_WG_ADDRESS_V6=2001:db8::2b"
expect_invalid space-host-lan-addresses \
  "HOST_LAN_ADDRESSES=192.0.2.10, 192.0.2.11" "WG_SUBNET_V4=203.0.113.0/24" \
  "WG_SUBNET_V6=2001:db8::/64" "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a" \
  "TRAEFIK_WG_ADDRESS_V4=203.0.113.43" "TRAEFIK_WG_ADDRESS_V6=2001:db8::2b"
# `*` in a folder that holds a file named 192.0.2.10: without `set -f` the glob expands to a valid address.
glob_dir="${work}/glob-dir"
mkdir -p "${glob_dir}"
: > "${glob_dir}/192.0.2.10"
run_cwd="${glob_dir}"
expect_invalid glob-host-lan-addresses \
  "HOST_LAN_ADDRESSES=*" "WG_SUBNET_V4=203.0.113.0/24" \
  "WG_SUBNET_V6=2001:db8::/64" "WG_ADDRESS_V4=203.0.113.42" "WG_ADDRESS_V6=2001:db8::2a" \
  "TRAEFIK_WG_ADDRESS_V4=203.0.113.43" "TRAEFIK_WG_ADDRESS_V6=2001:db8::2b"
run_cwd="${work}"

printf 'wg-home-dnat-test: %d passed, %d failed\n' "${passed}" "${failed}"
[ "${failed}" -eq 0 ]
