#!/bin/sh
# The rsync after-first-call hook for the stopped-window entered-ancestor-rename case: after pass 1 copied the
# source tree, it checks the destination copy STUB_ANCESTOR_SOURCE_COPY holds STUB_ANCESTOR_BEFORE_CONTENT
# (proving pass 1 copied it), rewrites source STUB_ANCESTOR_SOURCE_FILE in place with STUB_ANCESTOR_NEW_CONTENT
# (so the file is changed but its folder's mtime is not), and writes STUB_ANCESTOR_OTHER_LINE to
# STUB_ANCESTOR_OTHER_FILE so another folder is changed and the second stopped-window listing runs. It touches
# STUB_ANCESTOR_MARKER when set. The backup script must find rsync by name on PATH.
set -eu

source_file="${STUB_ANCESTOR_SOURCE_FILE:?}"
source_copy="${STUB_ANCESTOR_SOURCE_COPY:?}"
before_content="${STUB_ANCESTOR_BEFORE_CONTENT:?}"
new_content="${STUB_ANCESTOR_NEW_CONTENT:?}"
other_file="${STUB_ANCESTOR_OTHER_FILE:?}"

if [ ! -f "${source_file}" ] || [ ! -f "${source_copy}" ]; then
  echo "ancestor-rename hook: ${source_file} or ${source_copy} is missing" >&2
  exit 1
fi
if ! printf '%s\n' "${before_content}" | cmp -s -- - "${source_copy}"; then
  echo "ancestor-rename hook: ${source_copy} does not hold the pass 1 copy yet" >&2
  exit 1
fi
printf '%s\n' "${new_content}" > "${source_file}"
printf '%s\n' "${STUB_ANCESTOR_OTHER_LINE:-other}" > "${other_file}"
if [ -n "${STUB_ANCESTOR_MARKER:-}" ]; then
  : > "${STUB_ANCESTOR_MARKER}"
fi
