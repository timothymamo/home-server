#!/bin/sh
# The rsync after-first-call hook for the recopy-rule-decoy case. After pass 1 copied the source tree:
#   - it rewrites each listed source file with STUB_DECOY_DURING_LINE (the same byte size as the before line) and
#     restores its mtime from its destination copy with touch -r, so the re-copy's find lists it by its fresh
#     ctime while pass 2's quick check alone would leave the old content in place;
#   - it rewrites each decoy's destination copy with STUB_DECOY_ALTERED_LINE (the same byte size as the decoy's
#     source) and restores that copy's mtime from the unchanged old source decoy with touch -r, so pass 2's quick
#     check leaves the altered copy alone and only a re-copy rule that wrongly matches the decoy would overwrite
#     it with the source content.
# The listed names star*name, a\b*, x\[y] and [br]acket and the decoys ab* and starXname are this case's fixture
# names. It touches STUB_DECOY_MARKER when set. The backup script must find rsync by name on PATH.
set -eu

source_root="${STUB_DECOY_SOURCE_ROOT:?}"
destination_root="${STUB_DECOY_DESTINATION_ROOT:?}"
before_line="${STUB_DECOY_BEFORE_LINE:?}"
during_line="${STUB_DECOY_DURING_LINE:?}"
altered_line="${STUB_DECOY_ALTERED_LINE:?}"

before_size="$(printf '%s\n' "${before_line}" | wc -c | tr -d '[:space:]')"
during_size="$(printf '%s\n' "${during_line}" | wc -c | tr -d '[:space:]')"
altered_size="$(printf '%s\n' "${altered_line}" | wc -c | tr -d '[:space:]')"
if [ "${during_size}" -ne "${before_size}" ] || [ "${altered_size}" -ne "${before_size}" ]; then
  echo "recopy-decoy hook: the during and altered lines must have the before line's byte size" >&2
  exit 1
fi

require_line() {
  file=$1
  expected=$2
  if [ ! -f "${file}" ] || [ -L "${file}" ]; then
    echo "recopy-decoy hook: ${file} is not a regular file" >&2
    exit 1
  fi
  if ! printf '%s\n' "${expected}" | cmp -s -- - "${file}"; then
    echo "recopy-decoy hook: ${file} does not hold ${expected}" >&2
    exit 1
  fi
}

for name in 'star*name' 'a\b*' 'x\[y]' '[br]acket'; do
  source_file="${source_root}/${name}"
  destination_file="${destination_root}/${name}"
  require_line "${source_file}" "${before_line}"
  require_line "${destination_file}" "${before_line}"
  printf '%s\n' "${during_line}" > "${source_file}"
  touch -r "${destination_file}" "${source_file}"
done

for name in 'ab*' 'starXname'; do
  source_file="${source_root}/${name}"
  destination_file="${destination_root}/${name}"
  require_line "${source_file}" "${before_line}"
  require_line "${destination_file}" "${before_line}"
  printf '%s\n' "${altered_line}" > "${destination_file}"
  touch -r "${source_file}" "${destination_file}"
done

if [ -n "${STUB_DECOY_MARKER:-}" ]; then
  : > "${STUB_DECOY_MARKER}"
fi
