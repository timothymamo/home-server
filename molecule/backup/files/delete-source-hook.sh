#!/bin/sh
# The rsync after-first-call hook for the stopped-window deletion case: after pass 1 copied the source tree, it
# checks the destination copy of STUB_DELETE_SOURCE_FILE exists (proving pass 1 copied it), deletes the source
# file (as a service shutdown removing a database's -wal file would), and plants STUB_PLANT_DESTINATION_FILE at
# the destination with STUB_PLANT_LINE in a folder whose source did not change, so a stopped-window copy that
# swept the whole destination would delete it. It touches STUB_DELETE_MARKER when set. The backup script must
# find rsync by name on PATH.
set -eu

source_file="${STUB_DELETE_SOURCE_FILE:?}"
destination_copy="${STUB_DELETE_DESTINATION_COPY:?}"
plant_file="${STUB_PLANT_DESTINATION_FILE:?}"
plant_line="${STUB_PLANT_LINE:?}"

if [ ! -f "${source_file}" ]; then
  echo "delete-source hook: ${source_file} is missing" >&2
  exit 1
fi
if [ ! -f "${destination_copy}" ]; then
  echo "delete-source hook: ${destination_copy} does not hold the pass 1 copy yet" >&2
  exit 1
fi
rm -f -- "${source_file}"
printf '%s\n' "${plant_line}" > "${plant_file}"
if [ -n "${STUB_DELETE_MARKER:-}" ]; then
  : > "${STUB_DELETE_MARKER}"
fi
