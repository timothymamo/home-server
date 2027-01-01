#!/bin/bash
# The rsync after-first-call hook for the backup scenario's large re-copy warning case: after pass 1 copied the
# 5001-file source tree to the destination, it rewrites every regular file under STUB_MANY_SOURCE_ROOT with
# STUB_MANY_DURING_LINE (the same byte size as the before line, so rsync's size quick check cannot notice) and
# gives it its destination copy's exact mtime (touch -r), as a database written in place during pass 1 would
# leave it. STUB_MANY_LIMIT, when set, rewrites only that many regular files, so a case can pin the warning
# boundary. It refuses to run unless each destination copy exists, proving the tree reached the destination, and
# touches STUB_MANY_MARKER when set. The rsync stub runs it after the call named by STUB_RSYNC_AFTER_CALL returned.
set -eu

source_root="${STUB_MANY_SOURCE_ROOT:?}"
destination_root="${STUB_MANY_DESTINATION_ROOT:?}"
before_line="${STUB_MANY_BEFORE_LINE:?}"
during_line="${STUB_MANY_DURING_LINE:?}"
limit="${STUB_MANY_LIMIT:-}"

before_size="$(printf '%s\n' "${before_line}" | wc -c | tr -d '[:space:]')"
during_size="$(printf '%s\n' "${during_line}" | wc -c | tr -d '[:space:]')"
if [ "${before_size}" -ne "${during_size}" ]; then
  echo "rewrite-many hook: the during line must have the before line's byte size" >&2
  exit 1
fi
count=0
while IFS= read -r -d '' relative; do
  if [ -n "${limit}" ] && [ "${count}" -ge "${limit}" ]; then
    continue
  fi
  file="${source_root}/${relative}"
  target="${destination_root}/${relative}"
  if [ ! -f "${target}" ] || [ -L "${target}" ]; then
    echo "rewrite-many hook: ${target} does not exist" >&2
    exit 1
  fi
  printf '%s\n' "${during_line}" > "${file}"
  touch -r "${target}" "${file}"
  count=$((count + 1))
done < <(find "${source_root}" -type f -printf '%P\0')
if [ "${count}" -eq 0 ]; then
  echo "rewrite-many hook: no regular file under ${source_root}" >&2
  exit 1
fi
if [ -n "${STUB_MANY_MARKER:-}" ]; then
  : > "${STUB_MANY_MARKER}"
fi
