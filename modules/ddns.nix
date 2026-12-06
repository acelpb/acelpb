# Keeps the A and AAAA records of the NAS's names (GoDaddy DNS: local.acelpb.com, and
# grafana.acelpb.com for the Let's Encrypt check of modules/monitoring.nix, unlock.acelpb.com for
# modules/tank-unlock.nix) on its public addresses:
# - AAAA: <ISP prefix> + the fixed token set in configuration.nix, read from enp4s0.
# - A: the Proximus box's public IPv4 (the NAS is behind its NAT, so it asks api4.ipify.org).
#
# When it runs:
# - ddns-watch listens for IPv6 address changes on enp4s0 (netlink) and starts an update at once.
# - A timer every 15 minutes catches IPv4 changes: the public IPv4 is on the Proximus box, so the
#   NAS gets no event for it.
# GoDaddy is only called when an address differs from the last one sent (cached in
# /var/lib/ddns-update), plus once a day to catch records changed by hand. It never creates or
# deletes records: each one must already exist, exactly once (any address will do, the first run
# corrects it). An explicit record also overrides the zone's wildcard *.acelpb.com, which points at
# the OVH server.
#
# GoDaddy personal access token with only domains.domain:read and domains.dns:update, on the NAS:
#   install -d -m 700 /var/lib/secrets
#   (umask 077; cat > /var/lib/secrets/godaddy-token)   # paste, Enter, Ctrl-D
{
  config,
  lib,
  pkgs,
  secrets,
  ...
}:
let
  zone = "acelpb.com";
  names = [
    "local"
    "grafana"
    "unlock"
  ];
  interface = "enp4s0";
  suffix = secrets.network.ipv6Token;

  update = pkgs.writeShellApplication {
    name = "ddns-update";
    runtimeInputs = [
      pkgs.curl
      pkgs.findutils
      pkgs.iproute2
      pkgs.jq
    ];
    text = ''
      api="https://api.godaddy.com/v3/domains/zones/${zone}/dns-records"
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
        if [ -z "$previous" ]; then
          echo "IP first seen: $type $addr"
        elif [ "$previous" != "$addr" ]; then
          echo "IP change: $type $previous -> $addr"
        fi
        printf '%s' "$addr" >"$seen"
      }

      # sync NAME TYPE ADDRESS: point the single TYPE record of NAME.${zone} at ADDRESS.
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
          echo "expected exactly one $type record for $name.${zone}, found $count: not touching it" >&2
          return 1
        fi
        id=$(jq -r '.items[0].recordId' <<<"$records")
        current=$(jq -r '.items[0].data' <<<"$records")
        if [ "$current" = "$addr" ]; then
          echo "$name.${zone} $type already $addr"
        else
          body=$(jq -nc --arg name "$name" --arg type "$type" --arg addr "$addr" \
            '{name: $name, type: $type, data: $addr, ttl: 600}')
          call -X PUT -H "Content-Type: application/json" -d "$body" "$api/$id" >/dev/null
          echo "$name.${zone} $type: $current -> $addr"
        fi
        printf '%s' "$addr" >"$cache"
      }

      # sync_all TYPE ADDRESS: every name. One failing name does not stop the others.
      sync_all() {
        local name status=0
        observe "$1" "$2"
        for name in ${lib.escapeShellArgs names}; do
          sync "$name" "$1" "$2" || status=1
        done
        return "$status"
      }

      status=0

      ipv6=$(ip -6 -j addr show dev ${interface} scope global | jq -r --arg suffix "${suffix}" '
        [.[].addr_info[]
          | select(.family == "inet6" and (.deprecated | not) and (.tentative | not)
                   and (.local | endswith($suffix)))
          | .local][0] // empty')
      if [ -n "$ipv6" ]; then
        sync_all AAAA "$ipv6" || status=1
      elif ip -6 -j addr show dev ${interface} scope global | jq -e --arg suffix "${suffix}" '
          any(.[].addr_info[]; (.tentative // false) and (.local | endswith($suffix)))' >/dev/null; then
        # Just assigned, still being checked for duplicates (DAD, a second or two). Not an
        # error: ddns-watch starts this again as soon as the address is usable.
        echo "IPv6 address ending in ${suffix} still tentative: next run when it is ready"
      else
        echo "no usable IPv6 address ending in ${suffix} on ${interface}" >&2
        status=1
      fi

      ipv4=$(curl -4 -fsS --max-time 15 https://api4.ipify.org || true)
      if [[ $ipv4 =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
        sync_all A "$ipv4" || status=1
      else
        echo "could not get the public IPv4 address (got: ''${ipv4:-nothing})" >&2
        status=1
      fi

      exit "$status"
    '';
  };

  # Starts an update whenever an address ending in the token appears or goes away on the NIC.
  watch = pkgs.writeShellApplication {
    name = "ddns-watch";
    runtimeInputs = [
      pkgs.iproute2
      config.systemd.package
    ];
    text = ''
      ip -6 monitor address dev ${interface} | while read -r line; do
        case $line in
          *"${suffix}/"*) systemctl start --no-block ddns-update.service ;;
        esac
      done
    '';
  };
in
{
  systemd.services.ddns-update = {
    description = "Update the A and AAAA records of ${
      lib.concatMapStringsSep ", " (n: "${n}.${zone}") names
    }";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${update}/bin/ddns-update";
      LoadCredential = "token:/var/lib/secrets/godaddy-token";
      DynamicUser = true;
      StateDirectory = "ddns-update"; # cache of the last addresses sent
      # Sandboxing: it only needs to read addresses (netlink) and talk HTTPS.
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      NoNewPrivileges = true;
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_INET6"
        "AF_NETLINK"
      ];
      CapabilityBoundingSet = "";
    };
  };

  # Runs as root only to be allowed to start ddns-update; it does nothing else.
  systemd.services.ddns-watch = {
    description = "Start ddns-update when the IPv6 address of ${interface} changes";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-networkd.service" ];
    serviceConfig = {
      ExecStart = "${watch}/bin/ddns-watch";
      Restart = "always";
      RestartSec = "10s";
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      NoNewPrivileges = true;
      RestrictAddressFamilies = [
        "AF_UNIX"
        "AF_NETLINK"
      ];
    };
  };

  # Safety net for IPv4, which has no local event. Cheap: one request to ipify, and GoDaddy only
  # when something changed.
  systemd.timers.ddns-update = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "1min";
      OnUnitActiveSec = "15min";
    };
  };
}
