#!/bin/bash
# The rsync stub for the restore script's stale-target-before-copy case: when it is called for the main copy (an
# argument starting with --chown, not the manifest copy), it records the numeric owner, group and mode of the
# target's pre-existing stale/ and stale/old.txt in STUB_STALE_RECORD before running the real rsync, so the case
# can check that the restore already closed them before the copy. The restore script finds rsync by name on PATH.
set -euo pipefail

main_copy=""
for argument in "$@"; do
  case "${argument}" in
    --chown=*) main_copy=yes ;;
  esac
done

if [ -n "${main_copy}" ]; then
  if [ "$#" -lt 2 ]; then
    echo "rsync stub: expected a source and a destination" >&2
    exit 1
  fi
  if [ -z "${STUB_STALE_RECORD:-}" ]; then
    echo "rsync stub: STUB_STALE_RECORD is not set" >&2
    exit 1
  fi
  target_dir=""
  for argument in "$@"; do
    target_dir="${argument}"
  done
  target_dir="${target_dir%/}"
  {
    printf 'stale '
    stat -c '%u:%g %a' "${target_dir}/stale"
    printf 'stale/old.txt '
    stat -c '%u:%g %a' "${target_dir}/stale/old.txt"
  } >"${STUB_STALE_RECORD}"
fi

exec /usr/bin/rsync "$@"
