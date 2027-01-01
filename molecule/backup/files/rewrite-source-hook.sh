#!/bin/bash
# The rsync hook for the backup scenario's quiesce re-copy cases: after pass 1 copied the source tree to the
# destination, it rewrites every regular file under STUB_REWRITE_SOURCE_ROOT with STUB_REWRITE_DURING_LINE
# (checked to be the same byte size as the file, so rsync's size quick check cannot notice) and gives it the
# destination copy's exact mtime (touch -r), as a database written in place during pass 1 would leave it. It
# refuses to run unless each destination copy already holds STUB_REWRITE_BEFORE_LINE, proving pass 1 copied it,
# and touches STUB_REWRITE_MARKER when set. The rsync stub runs it after the call named by STUB_RSYNC_AFTER_CALL
# returned. It handles names holding a newline, a backslash, a leading dash, a wildcard, a trailing space or
# non-ASCII bytes.
set -eu

source_root="${STUB_REWRITE_SOURCE_ROOT:?}"
destination_root="${STUB_REWRITE_DESTINATION_ROOT:?}"
before_line="${STUB_REWRITE_BEFORE_LINE:?}"
during_line="${STUB_REWRITE_DURING_LINE:?}"

new_size="$(printf '%s\n' "${during_line}" | wc -c | tr -d '[:space:]')"
count=0
while IFS= read -r -d '' file; do
  relative="${file#"${source_root}"/}"
  target="${destination_root}/${relative}"
  if [ ! -f "${target}" ] || [ -L "${target}" ]; then
    echo "rewrite-source hook: ${target} does not exist" >&2
    exit 1
  fi
  if ! printf '%s\n' "${before_line}" | cmp -s -- - "${target}"; then
    echo "rewrite-source hook: ${target} does not hold the pass 1 copy yet" >&2
    exit 1
  fi
  old_size="$(stat -c %s -- "${file}")"
  if [ "${old_size}" -ne "${new_size}" ]; then
    echo "rewrite-source hook: new line is ${new_size} bytes, ${file} is ${old_size}: need the same size" >&2
    exit 1
  fi
  printf '%s\n' "${during_line}" > "${file}"
  touch -r "${target}" "${file}"
  count=$((count + 1))
done < <(find "${source_root}" -type f -print0)
if [ "${count}" -eq 0 ]; then
  echo "rewrite-source hook: no regular file under ${source_root}" >&2
  exit 1
fi
if [ -n "${STUB_REWRITE_MARKER:-}" ]; then
  : > "${STUB_REWRITE_MARKER}"
fi
