#!/bin/sh
# The chown and chmod stub for the backup scenario's swapped-component case: it runs the real /usr/bin command
# (dispatching on the name it was called as), keeps its exit status, and after a successful call, once the
# restore target's a/ folder is owned by the service account's uid, swaps the service account's child a/victim
# for a symlink to the outside folder, as a process of that account could. It writes STUB_SWAP_MARKER once, so
# the case can check the swap really happened. When STUB_CHOWN_LOG is set, every chown call appends its arguments
# after the options to that file, one per line, in the order chown received them, so the case can check the
# hand-over's post-order. The restore script finds chown and chmod by name on PATH.
set -eu

case "${0##*/}" in
  chown)
    real=/usr/bin/chown
    if [ -n "${STUB_CHOWN_LOG:-}" ]; then
      for argument in "$@"; do
        case "${argument}" in
          -h | --) ;;
          *) printf '%s\n' "${argument}" >>"${STUB_CHOWN_LOG}" ;;
        esac
      done
    fi
    ;;
  chmod) real=/usr/bin/chmod ;;
  *)
    echo "swap-component stub: called as ${0##*/}, expected chown or chmod" >&2
    exit 1
    ;;
esac

status=0
"${real}" "$@" || status=$?

if [ "${status}" -eq 0 ] && [ ! -e "${STUB_SWAP_MARKER:?}" ] && [ -e "${STUB_SWAP_TARGET:?}/a" ]; then
  if [ "$(stat -c '%u' "${STUB_SWAP_TARGET}/a")" = "${STUB_SWAP_OWNER:?}" ]; then
    mv -- "${STUB_SWAP_TARGET}/a/victim" "${STUB_SWAP_TARGET}/a/victim.moved"
    ln -s -- "${STUB_SWAP_OUTSIDE:?}" "${STUB_SWAP_TARGET}/a/victim"
    : >"${STUB_SWAP_MARKER}"
  fi
fi

exit "${status}"
