#!/usr/bin/env bash
# Runs mikefarah's yq v4, for dev/check-home-values.sh (issue #121) and its tests in make check.
#
# A yq on the PATH is used when it is mikefarah's v4 (the Mac's, from brew install yq). Otherwise yq is the
# release pinned below: on first use the script downloads its binary for this platform, checks it against the
# pinned SHA-256 and caches it under .cache/yq/<version>/ in the repository (git-ignored), so nothing is
# installed outside the repository (CLAUDE.md, rule 11) and the VM and CI need no yq of their own. A digest that
# does not match stops the run and caches nothing. The cached binary's digest is checked again on every use: one
# that no longer matches stops the run, and is neither run nor downloaded again. Renovate bumps the version and
# the four digests in one PR (the "# renovate:" comments, CLAUDE.md rule 7, .github/renovate.json5). Another yq
# on the PATH (the Python yq some Linux distributions ship) is never used.
#
# Usage: dev/yq.sh <yq arguments>       runs yq
#        dev/yq.sh --print-path         prints the path of the yq it would run, fetching the pinned one if needed
#        dev/yq.sh --print-path-only    prints the path of mikefarah's yq v4 on the PATH, or fails: never the
#                                       pinned copy (dev/check-home-values.sh's run on decrypted text)
set -euo pipefail

# The download's own directory, removed when the (sub)shell that downloads exits; empty until a download starts.
yq_work=""

# renovate: datasource=github-releases depName=mikefarah/yq
version="v4.55.1"
# SHA-256 of yq_<os>_<arch>, from the release's checksums file (the SHA-256 column checksums_hashes_order names).
# renovate: datasource=github-release-attachments depName=mikefarah/yq digestVersion=v4.55.1
sha256_linux_amd64="6e92be74575f4a03255b0aff9f7fcba37071a26c955387d4f62ca21ed4e190e9"
# renovate: datasource=github-release-attachments depName=mikefarah/yq digestVersion=v4.55.1
sha256_linux_arm64="69d0349df0e6b6bcedc7261d4672c09169505fbbbce277e4a20dcec8ee7580e9"
# renovate: datasource=github-release-attachments depName=mikefarah/yq digestVersion=v4.55.1
sha256_darwin_amd64="112156510d0b78a31ed1a6dc7277bf6c7e7b8914a5792e6df3864614e2947a4d"
# renovate: datasource=github-release-attachments depName=mikefarah/yq digestVersion=v4.55.1
sha256_darwin_arm64="62907c8dd0e5b1679716271c7f9b1e21f09678f0a2d3b02cbad27d86b3189c13"

die() {
  echo >&2 "yq: $*"
  exit 1
}

sha256() {
  if command -v sha256sum >/dev/null; then
    sha256sum "$1" | cut -d' ' -f1
  else
    shasum -a 256 "$1" | cut -d' ' -f1
  fi
}

# The pinned release, cached in the repository this script belongs to, whatever the caller's directory.
pinned_yq() {
  local os arch want cache bin asset got
  case "$(uname -s)" in
  Linux) os=linux ;;
  Darwin) os=darwin ;;
  *) die "no pinned release for $(uname -s)" ;;
  esac
  case "$(uname -m)" in
  x86_64 | amd64) arch=amd64 ;;
  aarch64 | arm64) arch=arm64 ;;
  *) die "no pinned release for $(uname -m)" ;;
  esac
  case "${os}_${arch}" in
  linux_amd64) want="${sha256_linux_amd64}" ;;
  linux_arm64) want="${sha256_linux_arm64}" ;;
  darwin_amd64) want="${sha256_darwin_amd64}" ;;
  darwin_arm64) want="${sha256_darwin_arm64}" ;;
  esac
  cache="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/.cache/yq/${version}"
  bin="${cache}/yq"
  asset="yq_${os}_${arch}"
  if [ -e "${bin}" ]; then
    # Checked on every use, never trusted for having been checked once: a changed binary is refused, not
    # replaced, so the run stops offline too.
    got="$(sha256 "${bin}")"
    [ "${got}" = "${want}" ] ||
      die "the cached ${bin}: SHA-256 ${got} does not match the pinned ${want}; remove it to fetch it again"
    [ -x "${bin}" ] || die "the cached ${bin} is not executable; remove it to fetch it again"
  else
    mkdir -p "${cache}"
    # Downloaded in a directory of its own beside the cache, moved into place only once checked, so an
    # interrupted or failed run never leaves a binary another run would trust. The trap is set here, not at the
    # top: find_yq runs in a command substitution, and a subshell does not inherit the EXIT trap.
    trap 'rm -rf "${yq_work}"' EXIT
    yq_work="$(mktemp -d "${cache}/.download.XXXXXX")"
    echo >&2 "yq: downloading ${asset} (${version}) into ${cache}"
    curl -fsSL --proto '=https' --tlsv1.2 --connect-timeout 20 --max-time 120 --retry 3 --retry-max-time 120 \
      -o "${yq_work}/${asset}" "https://github.com/mikefarah/yq/releases/download/${version}/${asset}" ||
      die "could not download ${asset}"
    got="$(sha256 "${yq_work}/${asset}")"
    [ "${got}" = "${want}" ] ||
      die "${asset}: SHA-256 ${got} does not match the pinned ${want}; nothing cached"
    chmod 0755 "${yq_work}/${asset}"
    mv -f "${yq_work}/${asset}" "${bin}"
  fi
  printf '%s\n' "${bin}"
}

# mikefarah's yq v4 on the PATH, or nothing (exit 1).
path_yq() {
  local found version_text=""
  found="$(command -v yq || true)"
  [ -n "${found}" ] || return 1
  version_text="$("${found}" --version 2>/dev/null || true)"
  case "${version_text}" in
  *mikefarah/yq*" v4."*) printf '%s\n' "${found}" ;;
  *) return 1 ;;
  esac
}

# mikefarah's yq v4 on the PATH, or the pinned one.
find_yq() {
  path_yq || pinned_yq
}

case "${1-}" in
--print-path)
  find_yq
  exit 0
  ;;
--print-path-only)
  path_yq || die "no mikefarah yq v4 on the PATH: brew install yq"
  exit 0
  ;;
esac
yq_bin="$(find_yq)"
exec "${yq_bin}" "$@"
