#!/bin/sh
# The docker stub for the backup scenario's quiesce cases: it records its argv, one line per call, to the file
# named by STUB_RECORD and succeeds. STUB_DOCKER_STOP_TOUCH names a file it creates on a compose stop, so a case
# can make findmnt fail from the check after the stops without guessing a call number. STUB_DOCKER_RESTART_MARKER
# names a file it creates on a compose restart and STUB_DOCKER_RESTART_SLEEP a number of seconds it sleeps there,
# so a case can send a second signal while the backup script is restarting a service. The backup script must find
# docker by name on PATH, so putting this stub first on PATH records the compose stop and start commands without
# Docker running in the container.
set -eu

if [ -z "${STUB_RECORD:-}" ]; then
  echo "docker stub: STUB_RECORD is not set" >&2
  exit 1
fi

{
  printf 'docker'
  for argument in "$@"; do
    printf ' %s' "$argument"
  done
  printf '\n'
} >> "$STUB_RECORD"

if [ -n "${STUB_DOCKER_STOP_TOUCH:-}" ]; then
  for argument in "$@"; do
    if [ "${argument}" = "stop" ]; then
      : > "${STUB_DOCKER_STOP_TOUCH}"
    fi
  done
fi

if [ -n "${STUB_DOCKER_RESTART_MARKER:-}" ] || [ -n "${STUB_DOCKER_RESTART_SLEEP:-}" ]; then
  for argument in "$@"; do
    if [ "${argument}" = "restart" ]; then
      if [ -n "${STUB_DOCKER_RESTART_MARKER:-}" ]; then
        : > "${STUB_DOCKER_RESTART_MARKER}"
      fi
      if [ -n "${STUB_DOCKER_RESTART_SLEEP:-}" ]; then
        sleep "${STUB_DOCKER_RESTART_SLEEP}"
      fi
    fi
  done
fi
