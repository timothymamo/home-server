#!/bin/bash
# The rsync stub for the restore script's failed-rsync case: it copies only the source's setuid-file with the
# real rsync, then fails, so the restore stops after a partial copy. The restore script finds rsync by name on
# PATH.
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
/usr/bin/rsync "${rsync_arguments[@]}" "${source_dir%/}/setuid-file" "${target_dir}"
exit 1
