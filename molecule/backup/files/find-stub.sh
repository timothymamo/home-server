#!/bin/sh
# The find stub for the backup scenario's stopped-window listing cases. It runs the real /usr/bin/find unless a
# case opts in with an environment variable:
#   - STUB_FIND_SLOW_SECONDS: a call whose arguments hold -newermt or -files0-from touches STUB_FIND_SLOW_MARKER
#     (when set) and sleeps that many seconds instead of finding, so the script's timeout can stop it in the
#     middle of the stopped-window listing;
#   - STUB_FIND_VANISH_PATH: a call whose arguments hold -files0-from first removes that path (a changed folder
#     listed by the first find that vanished before the second), touches STUB_FIND_VANISH_MARKER (when set) and
#     then runs the real find;
#   - STUB_FIND_RECREATE: with STUB_FIND_VANISH_PATH, such a call runs the real find and, when it succeeds,
#     recreates the removed path as an empty real folder before it exits (so a later listing's path is back
#     after the script dropped it);
#   - STUB_FIND_RENAME_FROM and STUB_FIND_RENAME_TO: such a call first moves that path (a changed folder listed by
#     the first find that was renamed before the second), touches STUB_FIND_RENAME_MARKER (when set) and then
#     runs the real find.
# The backup script must find find by name on PATH for these cases to slow or shorten its listings.
set -eu

stopped_window_listing=""
second_listing=""
for argument in "$@"; do
  case "${argument}" in
    -newermt) stopped_window_listing=yes ;;
    -files0-from)
      stopped_window_listing=yes
      second_listing=yes
      ;;
  esac
done

if [ -n "${stopped_window_listing}" ] && [ -n "${STUB_FIND_SLOW_SECONDS:-}" ]; then
  if [ -n "${STUB_FIND_SLOW_MARKER:-}" ]; then
    : > "${STUB_FIND_SLOW_MARKER}"
  fi
  exec sleep "${STUB_FIND_SLOW_SECONDS}"
fi

if [ -n "${second_listing}" ] && [ -n "${STUB_FIND_VANISH_PATH:-}" ]; then
  rm -rf -- "${STUB_FIND_VANISH_PATH:?}"
  if [ -n "${STUB_FIND_VANISH_MARKER:-}" ]; then
    : > "${STUB_FIND_VANISH_MARKER}"
  fi
fi

if [ -n "${second_listing}" ] && [ -n "${STUB_FIND_RENAME_FROM:-}" ]; then
  if [ -z "${STUB_FIND_RENAME_TO:-}" ]; then
    echo "find stub: STUB_FIND_RENAME_FROM needs STUB_FIND_RENAME_TO" >&2
    exit 1
  fi
  mv -- "${STUB_FIND_RENAME_FROM:?}" "${STUB_FIND_RENAME_TO:?}"
  if [ -n "${STUB_FIND_RENAME_MARKER:-}" ]; then
    : > "${STUB_FIND_RENAME_MARKER}"
  fi
fi

if [ -n "${second_listing}" ] && [ -n "${STUB_FIND_RECREATE:-}" ]; then
  if [ -z "${STUB_FIND_VANISH_PATH:-}" ]; then
    echo "find stub: STUB_FIND_RECREATE needs STUB_FIND_VANISH_PATH" >&2
    exit 1
  fi
  status=0
  /usr/bin/find "$@" || status=$?
  if [ "${status}" -eq 0 ]; then
    mkdir -p -- "${STUB_FIND_VANISH_PATH:?}"
  fi
  exit "${status}"
fi

exec /usr/bin/find "$@"
