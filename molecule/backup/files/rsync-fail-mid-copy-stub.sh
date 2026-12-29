#!/bin/bash
# The rsync stub for the restore script's failed-rsync case: it copies the source's setuid-file and setgid-file
# with the real rsync, passing the restore script's own arguments so its --chmod applies, records both copied
# files' numeric owner, group and mode in STUB_MODE_RECORD, then fails, so the restore stops after a partial copy
# whose modes on disk are the copy's own, before the restore's EXIT trap closes them. The restore script finds
# rsync by name on PATH.
set -euo pipefail

arguments=("$@")
count=${#arguments[@]}
if [ "${count}" -lt 2 ]; then
  echo "rsync stub: expected a source and a destination" >&2
  exit 1
fi

source_dir="${arguments[$((count - 2))]}"
target_dir="${arguments[$((count - 1))]}"
rsync_arguments=("${arguments[@]:0:$((count - 2))}")
/usr/bin/rsync "${rsync_arguments[@]}" "${source_dir%/}/setuid-file" "${source_dir%/}/setgid-file" \
  "${target_dir}"
if [ -z "${STUB_MODE_RECORD:-}" ]; then
  echo "rsync stub: STUB_MODE_RECORD is not set" >&2
  exit 1
fi
{
  printf 'setuid-file '
  stat -c '%u:%g %a' "${target_dir%/}/setuid-file"
  printf 'setgid-file '
  stat -c '%u:%g %a' "${target_dir%/}/setgid-file"
} >"${STUB_MODE_RECORD}"
exit 1
