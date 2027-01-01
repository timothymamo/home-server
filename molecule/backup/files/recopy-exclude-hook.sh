#!/bin/sh
# The rsync after-first-call hook for the recopy-exclude case: after pass 1 copied the keep file, it checks the
# destination copy holds STUB_RECOPY_EXCLUDE_BEFORE_LINE, writes STUB_RECOPY_EXCLUDE_CHANGED_LINE to the source
# file and gives it the destination copy's exact mtime (touch -r, so pass 2's quick check cannot mask a missing
# re-copy) so the re-copy has a changed regular file to copy, and creates the new file
# STUB_RECOPY_EXCLUDE_CACHE_FILE under the excluded folder after pass 1. It touches
# STUB_RECOPY_EXCLUDE_MARKER when set. The backup script must find rsync by name on PATH.
set -eu

keep_file="${STUB_RECOPY_EXCLUDE_KEEP_FILE:?}"
keep_copy="${STUB_RECOPY_EXCLUDE_KEEP_COPY:?}"
before_line="${STUB_RECOPY_EXCLUDE_BEFORE_LINE:?}"
changed_line="${STUB_RECOPY_EXCLUDE_CHANGED_LINE:?}"
cache_file="${STUB_RECOPY_EXCLUDE_CACHE_FILE:?}"
cache_line="${STUB_RECOPY_EXCLUDE_CACHE_LINE:?}"

if [ ! -f "${keep_file}" ] || [ ! -f "${keep_copy}" ]; then
  echo "recopy-exclude hook: ${keep_file} or ${keep_copy} is missing" >&2
  exit 1
fi
if ! printf '%s\n' "${before_line}" | cmp -s -- - "${keep_copy}"; then
  echo "recopy-exclude hook: ${keep_copy} does not hold the pass 1 copy yet" >&2
  exit 1
fi
printf '%s\n' "${changed_line}" > "${keep_file}"
touch -r "${keep_copy}" "${keep_file}"
printf '%s\n' "${cache_line}" > "${cache_file}"
if [ -n "${STUB_RECOPY_EXCLUDE_MARKER:-}" ]; then
  : > "${STUB_RECOPY_EXCLUDE_MARKER}"
fi
