#!/usr/bin/env bash
# Push notification while the pool is locked (default.nix: at boot, then hourly).
# Environment (set by the unit): POOL, UNLOCK_URL; the ntfy.sh topic is a systemd credential.
# The topic goes to curl through a config file descriptor, not on the command line, where any
# user could read it in the process list.

: "${POOL:?}" "${UNLOCK_URL:?}"
topic=$(<"$CREDENTIALS_DIRECTORY/topic")

curl -fsS --max-time 30 --retry 5 --retry-all-errors \
  -H "Title: acelpb: $POOL is locked" \
  -H "Priority: high" \
  -H "Tags: lock" \
  -H "Click: $UNLOCK_URL" \
  -d "The NAS restarted. Tap to unlock." \
  --config <(printf 'url = "https://ntfy.sh/%s"\n' "$topic") >/dev/null
