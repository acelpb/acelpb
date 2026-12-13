# Keeps the A and AAAA records of the NAS's names (GoDaddy DNS: local.acelpb.com, and
# grafana.acelpb.com for the Let's Encrypt check of modules/monitoring.nix, unlock.acelpb.com for
# modules/tank-unlock/, media.acelpb.com for modules/media.nix) on its public addresses:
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
    "media"
  ];
  interface = "enp4s0";
  suffix = secrets.network.ipv6Token;
  sandbox = import ../../lib/sandbox.nix;
  trigger = "/run/ddns-watch/trigger";

  # The scripts are plain files next to this one (update.sh, watch.sh); the values above reach
  # them through the units' environment. writeShellApplication runs shellcheck at build time.

  update = pkgs.writeShellApplication {
    name = "ddns-update";
    runtimeInputs = [
      pkgs.curl
      pkgs.findutils
      pkgs.iproute2
      pkgs.jq
    ];
    text = builtins.readFile ./update.sh;
  };

  # Signals an update whenever an address ending in the token appears or goes away on the NIC.
  watch = pkgs.writeShellApplication {
    name = "ddns-watch";
    runtimeInputs = [ pkgs.iproute2 ];
    text = builtins.readFile ./watch.sh;
  };
in
{
  systemd.services.ddns-update = {
    description = "Update the A and AAAA records of ${
      lib.concatMapStringsSep ", " (n: "${n}.${zone}") names
    }";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    environment = {
      ZONE = zone;
      NAMES = lib.concatStringsSep " " names;
      INTERFACE = interface;
      SUFFIX = suffix;
    };
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${update}/bin/ddns-update";
      LoadCredential = "token:/var/lib/secrets/godaddy-token";
      DynamicUser = true;
      StateDirectory = "ddns-update"; # cache of the last addresses sent
    }
    # It only reads addresses (netlink) and talks HTTPS.
    // sandbox.strict
    // {
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_INET6"
        "AF_NETLINK"
      ];
    };
  };

  # The watcher has no right to start units. It writes to a file in its runtime directory, and
  # systemd starts ddns-update when that file changes (ddns-update.path).
  systemd.services.ddns-watch = {
    description = "Signal ddns-update when the IPv6 address of ${interface} changes";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-networkd.service" ];
    environment = {
      INTERFACE = interface;
      SUFFIX = suffix;
    };
    serviceConfig = {
      ExecStart = "${watch}/bin/ddns-watch";
      Restart = "always";
      RestartSec = "10s";
      DynamicUser = true;
      RuntimeDirectory = "ddns-watch";
      # Readable by systemd (root) only; nothing else needs the file.
      RuntimeDirectoryMode = "0700";
    }
    // sandbox.strict
    // {
      RestrictAddressFamilies = [ "AF_NETLINK" ];
      IPAddressDeny = "any";
    };
  };

  systemd.paths.ddns-update = {
    wantedBy = [ "multi-user.target" ];
    pathConfig.PathChanged = trigger;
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
