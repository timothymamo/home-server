#!/bin/sh
# The rsync hook for the backup scenario's quiesce re-copy case: after pass 1 copied the source file to the
# destination, it rewrites STUB_REWRITE_SOURCE with one line from STUB_REWRITE_LINE (checked to be the same byte
# size as the source file, so rsync's size quick check cannot notice) and gives it the destination copy's exact
# mtime (touch -r STUB_REWRITE_DESTINATION), as a database written in place during pass 1 would leave it. It
# refuses to run unless the destination copy already holds STUB_REWRITE_DESTINATION_LINE, proving pass 1 copied
# it, and touches STUB_REWRITE_MARKER when set. The rsync stub runs it after the call named by
# STUB_RSYNC_AFTER_CALL returned.
set -eu

source="${STUB_REWRITE_SOURCE:?}"
destination="${STUB_REWRITE_DESTINATION:?}"
line="${STUB_REWRITE_LINE:?}"

if [ ! -f "${destination}" ]; then
  echo "rewrite-source hook: ${destination} does not exist" >&2
  exit 1
fi
if [ "$(cat -- "${destination}")" != "${STUB_REWRITE_DESTINATION_LINE:?}" ]; then
  echo "rewrite-source hook: ${destination} does not hold the pass 1 copy yet" >&2
  exit 1
fi
old_size="$(stat -c %s -- "${source}")"
new_size="$(printf '%s\n' "${line}" | wc -c | tr -d '[:space:]')"
if [ "${old_size}" -ne "${new_size}" ]; then
  echo "rewrite-source hook: new line is ${new_size} bytes, source is ${old_size}: need the same size" >&2
  exit 1
fi

printf '%s\n' "${line}" > "${source}"
touch -r "${destination}" "${source}"
if [ -n "${STUB_REWRITE_MARKER:-}" ]; then
  : > "${STUB_REWRITE_MARKER}"
fi
