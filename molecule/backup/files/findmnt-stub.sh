#!/bin/sh
# The findmnt stub for the backup scenario's destination re-check case: when STUB_FINDMNT_FAIL_FLAG names an
# existing file, it fails as if findmnt found no file system at the destination; otherwise it runs the real
# /usr/bin/findmnt. The backup script must find findmnt by name on PATH for the case to simulate the destination
# leaving the mount after the first check.
set -eu

if [ -n "${STUB_FINDMNT_FAIL_FLAG:-}" ] && [ -e "${STUB_FINDMNT_FAIL_FLAG}" ]; then
  echo "findmnt stub: simulated failure for ${STUB_FINDMNT_FAIL_FLAG}" >&2
  exit 1
fi

exec /usr/bin/findmnt "$@"
