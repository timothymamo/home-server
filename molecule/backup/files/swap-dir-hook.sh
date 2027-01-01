#!/bin/sh
# The rsync hook for the backup scenario's symlink-swap case: after pass 1 copied the new file under
# STUB_SWAP_DIR to the destination, it moves STUB_SWAP_DIR aside and replaces it with a symlink to
# STUB_SWAP_OUTSIDE, so a re-copy that resolved a stored name through the kernel would read the outside file.
# It refuses to run unless STUB_SWAP_DESTINATION_COPY exists, proving pass 1 copied the file, and touches
# STUB_SWAP_MARKER when set. The rsync stub runs it after the call named by STUB_RSYNC_AFTER_CALL returned.
set -eu

dir="${STUB_SWAP_DIR:?}"
outside="${STUB_SWAP_OUTSIDE:?}"
destination="${STUB_SWAP_DESTINATION_COPY:?}"

if [ ! -d "${dir}" ]; then
  echo "swap-dir hook: ${dir} is not a folder" >&2
  exit 1
fi
if [ ! -d "${outside}" ]; then
  echo "swap-dir hook: ${outside} is not a folder" >&2
  exit 1
fi
if [ ! -f "${destination}" ]; then
  echo "swap-dir hook: ${destination} does not exist" >&2
  exit 1
fi

mv -- "${dir}" "${dir}.old"
ln -s -- "${outside}" "${dir}"
if [ -n "${STUB_SWAP_MARKER:-}" ]; then
  : > "${STUB_SWAP_MARKER}"
fi
