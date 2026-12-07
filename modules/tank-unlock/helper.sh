#!/usr/bin/env bash
# Root helper of the unlock page (default.nix), one instance per connection on its socket.
# Reads one line: "status" or "unlock <key>". Answers one word: locked, unlocked, already,
# wrong, invalid.
#
# Environment (set by the unit): POOL, START_AFTER_UNLOCK (space-separated units).
# Wrapped by writeShellApplication: strict mode, shellcheck at build, zfs and systemctl on PATH.

: "${POOL:?}" "${START_AFTER_UNLOCK:?}"
read -r -a start_after_unlock <<<"$START_AFTER_UNLOCK"

line=""
IFS= read -r -t 10 -n 100 line || true

keystatus() { zfs get -H -o value keystatus "$POOL"; }

case $line in
  status)
    if [ "$(keystatus)" = available ]; then echo unlocked; else echo locked; fi
    ;;
  "unlock "*)
    key=${line#unlock }
    if [[ ! $key =~ ^[0-9a-f]{64}$ ]]; then
      echo invalid
    elif [ "$(keystatus)" = available ]; then
      echo already
    elif ! printf '%s\n' "$key" | zfs load-key -L prompt "$POOL" 2>/dev/null; then
      echo "unlock attempt with a wrong key" >&2
      echo wrong
    else
      echo "$POOL unlocked" >&2
      zfs mount -a
      systemctl start --no-block "${start_after_unlock[@]}"
      echo unlocked
    fi
    ;;
  *)
    echo invalid
    ;;
esac
