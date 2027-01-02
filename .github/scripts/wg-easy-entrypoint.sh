#!/usr/bin/env bash
# Checks that wg-easy's entrypoint: and command: in the proxy stack's compose file still match the pinned image
# (issue #153). The compose file runs ./wg-easy/home-dnat.sh first and then execs the image's own entrypoint with
# the image's command (issue #148): an entrypoint set in Compose clears the image's command, so both are repeated
# there, and a new image could change either without a word in its tag. CI's lint job pulls the image the compose
# file pins and hands its config here (.github/workflows/ci.yml).
#
# The compose file's wg-easy service must have:
#   entrypoint: [/bin/sh, -c, "<anything> && exec <the image's Entrypoint, joined by spaces> \"$$@\"", <$0>]
#   command:    the image's Cmd, item for item.
# Each Entrypoint item must be a plain word (letters, digits and / . _ -), so joining them by spaces is the list.
#
# Usage: .github/scripts/wg-easy-entrypoint.sh <compose.yaml> <image-config.json>
# <image-config.json> is the output of docker image inspect --format '{{json .Config}}' <image>.
# Prints what matches or what differs; exits 0 on a match, 1 on a mismatch, 2 on a usage or read error.
set -euo pipefail
export LC_ALL=C

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${script_dir}/../.." && pwd)"

die() {
  printf 'wg-easy-entrypoint: %s\n' "$1" >&2
  exit "${2:-2}"
}

mismatch() {
  printf 'wg-easy-entrypoint: %s\n' "$1" >&2
  failed=1
}

[ "$#" -eq 2 ] || die "usage: wg-easy-entrypoint.sh <compose.yaml> <image-config.json>"
compose="$1"
config="$2"
[ -f "${compose}" ] || die "no compose file: ${compose}"
[ -f "${config}" ] || die "no image config: ${config}"
command -v jq > /dev/null || die "jq is not installed"
yq="$("${repo_root}/dev/yq.sh" --print-path)" || die "no yq (dev/yq.sh)"

compose_json="$("${yq}" -o=json '.' "${compose}")" || die "cannot read ${compose}"
config_json="$(jq -c '.' "${config}")" || die "cannot read ${config}"

service="$(jq -c '.services["wg-easy"] // empty' <<< "${compose_json}")"
[ -n "${service}" ] || die "the compose file has no wg-easy service" 1

failed=0

# The image's Entrypoint, as the words the compose entrypoint's shell line must exec.
image_entrypoint="$(jq -r '(.Entrypoint // []) | if all(.[]; type == "string" and test("^[A-Za-z0-9/._-]+$"))
  then join(" ") else "" end' <<< "${config_json}")"
if [ -z "${image_entrypoint}" ]; then
  mismatch "the image's Entrypoint is empty or not plain words: stacks/proxy/compose.yaml cannot exec it as it is"
else
  expected_tail=" && exec ${image_entrypoint} \"\$\$@\""
  shell_line="$(jq -r '.entrypoint | if type == "array" and length == 4 and .[0] == "/bin/sh" and .[1] == "-c"
    and (.[2] | type) == "string" then .[2] else "" end' <<< "${service}")"
  if [ -z "${shell_line}" ]; then
    mismatch "wg-easy's entrypoint is not [/bin/sh, -c, <line>, <\$0>] in ${compose}"
  elif [[ "${shell_line}" != *"${expected_tail}" ]]; then
    mismatch "wg-easy's entrypoint does not end with '${expected_tail# }', the image's Entrypoint; it is '${shell_line}'"
  else
    printf 'wg-easy-entrypoint: the entrypoint execs the image'"'"'s Entrypoint: %s\n' "${image_entrypoint}"
  fi
fi

# The image's Cmd, item for item, as wg-easy's command.
image_cmd="$(jq -c '.Cmd // []' <<< "${config_json}")"
compose_cmd="$(jq -c '.command // [] | if type == "array" then . else [.] end' <<< "${service}")"
if [ "${image_cmd}" != "${compose_cmd}" ]; then
  mismatch "wg-easy's command ${compose_cmd} is not the image's Cmd ${image_cmd}"
else
  printf 'wg-easy-entrypoint: the command is the image'"'"'s Cmd: %s\n' "${image_cmd}"
fi

if [ "${failed}" -ne 0 ]; then
  printf 'wg-easy-entrypoint: set wg-easy'"'"'s entrypoint: and command: in %s again from the image\n' "${compose}" >&2
  exit 1
fi
