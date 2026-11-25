# Keeps the A and AAAA records of local.acelpb.com (GoDaddy DNS) on the NAS's public addresses:
# - AAAA: <ISP prefix> + the fixed token set in configuration.nix, read from enp4s0.
# - A: the Proximus box's public IPv4 (the NAS is behind its NAT, so it asks api4.ipify.org).
#
# When it runs:
# - ddns-watch listens for IPv6 address changes on enp4s0 (netlink) and starts an update at once.
# - A timer every 15 minutes catches IPv4 changes: the public IPv4 is on the Proximus box, so the
#   NAS gets no event for it.
# GoDaddy is only called when an address differs from the last one sent (cached in
# /var/lib/ddns-update), plus once a day to catch records changed by hand. It never creates or
# deletes records: each one must already exist, exactly once.
#
# GoDaddy personal access token with only domains.domain:read and domains.dns:update, on the NAS:
#   install -d -m 700 /var/lib/secrets
#   (umask 077; cat > /var/lib/secrets/godaddy-token)   # paste, Enter, Ctrl-D
{
  config,
  pkgs,
  secrets,
  ...
}:
let
  zone = "acelpb.com";
  name = "local";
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

      # sync TYPE ADDRESS: point the single TYPE record of ${name}.${zone} at ADDRESS.
      sync() {
        local type=$1 addr=$2 seen previous cache records count id current body

        # Log every address the NAS observes, whatever happens with DNS, to study how often
        # Proximus changes them: journalctl -u ddns-update -g '^IP (change|first seen):'
        seen="$STATE_DIRECTORY/seen-$type"
        previous=$(cat "$seen" 2>/dev/null || true)
        if [ -z "$previous" ]; then
          echo "IP first seen: $type $addr"
        elif [ "$previous" != "$addr" ]; then
          echo "IP change: $type $previous -> $addr"
        fi
        printf '%s' "$addr" >"$seen"

        # Same address as last time, checked with GoDaddy less than a day ago: nothing to do.
        cache="$STATE_DIRECTORY/$type"
        if [ -f "$cache" ] && [ "$(<"$cache")" = "$addr" ] &&
          [ -z "$(find "$cache" -mmin +1440)" ]; then
          return 0
        fi
        records=$(call "$api?type=$type&name=${name}")
        count=$(jq '.items | length' <<<"$records")
        if [ "$count" != 1 ]; then
          echo "expected exactly one $type record for ${name}.${zone}, found $count: not touching it" >&2
          return 1
        fi
        id=$(jq -r '.items[0].recordId' <<<"$records")
        current=$(jq -r '.items[0].data' <<<"$records")
        if [ "$current" = "$addr" ]; then
          echo "${name}.${zone} $type already $addr"
        else
          body=$(jq -nc --arg type "$type" --arg addr "$addr" \
            '{name: "${name}", type: $type, data: $addr, ttl: 600}')
          call -X PUT -H "Content-Type: application/json" -d "$body" "$api/$id" >/dev/null
          echo "${name}.${zone} $type: $current -> $addr"
        fi
        printf '%s' "$addr" >"$cache"
      }

      status=0

      ipv6=$(ip -6 -j addr show dev ${interface} scope global | jq -r --arg suffix "${suffix}" '
        [.[].addr_info[]
          | select(.family == "inet6" and (.deprecated | not) and (.tentative | not)
                   and (.local | endswith($suffix)))
          | .local][0] // empty')
      if [ -n "$ipv6" ]; then
        sync AAAA "$ipv6" || status=1
      else
        echo "no usable IPv6 address ending in ${suffix} on ${interface}" >&2
        status=1
      fi

      ipv4=$(curl -4 -fsS --max-time 15 https://api4.ipify.org || true)
      if [[ $ipv4 =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
        sync A "$ipv4" || status=1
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
    description = "Update the A and AAAA records of ${name}.${zone}";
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
