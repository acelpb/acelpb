#!/usr/bin/env bash
# Signals ddns-update whenever an address ending in the token appears or goes away on the NIC:
# writes the event to $RUNTIME_DIRECTORY/trigger, and ddns-update.path starts the update.
# Runs as a dynamic user, which may not start units itself.
# Environment (set by the unit): INTERFACE, SUFFIX; RUNTIME_DIRECTORY from systemd.

: "${INTERFACE:?}" "${SUFFIX:?}" "${RUNTIME_DIRECTORY:?}"

# Each router advertisement (about once a minute from the Proximus box) renews the address's
# lifetimes, and the kernel reports the same address again. Those repeats are skipped: only a
# different line (new address, flags such as tentative changing, or "Deleted") signals an update.
last=""
ip -6 monitor address dev "$INTERFACE" | while read -r line; do
  case $line in
    *"$SUFFIX/"*)
      if [ "$line" != "$last" ]; then
        last=$line
        printf '%s\n' "$line" >"$RUNTIME_DIRECTORY/trigger"
      fi
      ;;
  esac
done
