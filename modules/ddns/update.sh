#!/usr/bin/env bash
# Points the A and AAAA records of every name at the NAS's public addresses (default.nix).
# Environment (set by the unit): ZONE, NAMES (space-separated), INTERFACE, SUFFIX (the fixed
# IPv6 token); the GoDaddy token is a systemd credential.
# Wrapped by writeShellApplication: strict mode, shellcheck at build, tools on PATH.

: "${ZONE:?}" "${NAMES:?}" "${INTERFACE:?}" "${SUFFIX:?}"
read -r -a names <<<"$NAMES"

api="https://api.godaddy.com/v3/domains/zones/$ZONE/dns-records"
token=$(<"$CREDENTIALS_DIRECTORY/token")

# The token goes to curl through a config file descriptor, never on the command line,
# where any user could read it in the process list.
call() {
  curl --fail-with-body -sS --max-time 30 \
    --config <(printf 'header = "Authorization: Bearer %s"\n' "$token") "$@"
}

# observe TYPE ADDRESS: log every address the NAS observes, whatever happens with DNS, to
# study how often Proximus changes them: journalctl -u ddns-update -g '^IP (change|first seen):'
observe() {
  local type=$1 addr=$2 seen previous

  seen="$STATE_DIRECTORY/seen-$type"
  previous=$(cat "$seen" 2>/dev/null || true)
  # Written only when the address changes, not on every run.
  if [ "$previous" = "$addr" ]; then
    return 0
  elif [ -z "$previous" ]; then
    echo "IP first seen: $type $addr"
  else
    echo "IP change: $type $previous -> $addr"
  fi
  printf '%s' "$addr" >"$seen"
}

# sync NAME TYPE ADDRESS: point the single TYPE record of NAME.$ZONE at ADDRESS.
sync() {
  local name=$1 type=$2 addr=$3 cache records count id current body

  # Same address as last time, checked with GoDaddy less than a day ago: nothing to do.
  cache="$STATE_DIRECTORY/$name-$type"
  if [ -f "$cache" ] && [ "$(<"$cache")" = "$addr" ] &&
    [ -z "$(find "$cache" -mmin +1440)" ]; then
    return 0
  fi
  records=$(call "$api?type=$type&name=$name")
  count=$(jq '.items | length' <<<"$records")
  if [ "$count" != 1 ]; then
    echo "expected exactly one $type record for $name.$ZONE, found $count: not touching it" >&2
    return 1
  fi
  id=$(jq -r '.items[0].recordId' <<<"$records")
  # The id goes into the URL path: accept nothing but an id-shaped string from the API.
  if [[ ! $id =~ ^[A-Za-z0-9_-]{1,64}$ ]]; then
    echo "unexpected record id for $name.$ZONE $type from GoDaddy: not touching it" >&2
    return 1
  fi
  current=$(jq -r '.items[0].data' <<<"$records")
  if [ "$current" = "$addr" ]; then
    echo "$name.$ZONE $type already $addr"
  else
    body=$(jq -nc --arg name "$name" --arg type "$type" --arg addr "$addr" \
      '{name: $name, type: $type, data: $addr, ttl: 600}')
    call -X PUT -H "Content-Type: application/json" -d "$body" "$api/$id" >/dev/null
    echo "$name.$ZONE $type: $current -> $addr"
  fi
  printf '%s' "$addr" >"$cache"
}

# sync_all TYPE ADDRESS: every name. One failing name does not stop the others.
sync_all() {
  local name status=0
  observe "$1" "$2"
  for name in "${names[@]}"; do
    sync "$name" "$1" "$2" || status=1
  done
  return "$status"
}

status=0

ipv6=$(ip -6 -j addr show dev "$INTERFACE" scope global | jq -r --arg suffix "$SUFFIX" '
  [.[].addr_info[]
    | select(.family == "inet6" and (.deprecated | not) and (.tentative | not)
             and (.local | endswith($suffix)))
    | .local][0] // empty')
if [ -n "$ipv6" ]; then
  sync_all AAAA "$ipv6" || status=1
elif ip -6 -j addr show dev "$INTERFACE" scope global | jq -e --arg suffix "$SUFFIX" '
    any(.[].addr_info[]; (.tentative // false) and (.local | endswith($suffix)))' >/dev/null; then
  # Just assigned, still being checked for duplicates (DAD, a second or two). Not an
  # error: ddns-watch starts this again as soon as the address is usable.
  echo "IPv6 address ending in $SUFFIX still tentative: next run when it is ready"
else
  echo "no usable IPv6 address ending in $SUFFIX on $INTERFACE" >&2
  status=1
fi

ipv4=$(curl -4 -fsS --max-time 15 https://api4.ipify.org || true)
if [[ $ipv4 =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
  sync_all A "$ipv4" || status=1
else
  echo "could not get the public IPv4 address (got: ${ipv4:-nothing})" >&2
  status=1
fi

exit "$status"
