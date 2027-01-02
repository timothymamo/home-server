#!/bin/sh
# The rsync after-first-call hook for the entered-but-unchanged-folder case: after pass 1 copied the source tree,
# it checks the destination holds the pass 1 copy of STUB_ENTERED_SOURCE_FILE, rewrites that source file with
# STUB_ENTERED_NEW_CONTENT, touches the file's folder so only that folder is listed as changed (the folder above
# is entered but unchanged), and plants STUB_ENTERED_PLANT_DESTINATION_FILE at the destination with
# STUB_ENTERED_PLANT_LINE. It touches STUB_ENTERED_MARKER when set. The backup script must find rsync by name on
# PATH.
set -eu

source_file="${STUB_ENTERED_SOURCE_FILE:?}"
source_copy="${STUB_ENTERED_SOURCE_COPY:?}"
new_content="${STUB_ENTERED_NEW_CONTENT:?}"
plant_file="${STUB_ENTERED_PLANT_DESTINATION_FILE:?}"
plant_line="${STUB_ENTERED_PLANT_LINE:?}"
folder="${source_file%/*}"

if [ ! -f "${source_file}" ] || [ ! -f "${source_copy}" ]; then
  echo "entered-folder hook: ${source_file} or ${source_copy} is missing" >&2
  exit 1
fi
printf '%s\n' "${new_content}" > "${source_file}"
touch -- "${folder}"
printf '%s\n' "${plant_line}" > "${plant_file}"
if [ -n "${STUB_ENTERED_MARKER:-}" ]; then
  : > "${STUB_ENTERED_MARKER}"
fi
