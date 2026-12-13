# nginx, shared by every site on the NAS (Nextcloud, Grafana, …): their names, who may reach them,
# TLS settings, Let's Encrypt, and a catch-all so plain HTTP is never served.
#
# - sites.hosts below is the one list of the NAS's names. Each module reads its own name
#   (config.sites.hosts.<site>.fqdn) and declares its nginx virtual host under it.
#   modules/ddns/ keeps the public A and AAAA records of all of them (the home-only sites need
#   them for the Let's Encrypt check), and on the LAN Blocky answers them with the NAS's own
#   addresses (modules/pihole.nix). A new site: one line here, plus its records created once at
#   GoDaddy (see modules/ddns/).
# - Sites are home-only unless public = true: nginx answers 403 to any address outside the home
#   network, whatever Host header it sends. The rules are on the HTTPS server only; port 80 (the
#   redirect and the Let's Encrypt check) stays open to everyone.
# - Port 80 only redirects to https:// (each site with forceSSL, and the catch-all below for any
#   other name or a bare IP). The only exception is /.well-known/acme-challenge, which Let's
#   Encrypt must reach over HTTP.
# - Port 443 with a name the NAS has no site for: the TLS handshake is refused, so no certificate
#   (and no site name) is shown to scanners.
{
  config,
  lib,
  secrets,
  ...
}:
let
  inherit (lib) mkOption types;
  cfg = config.sites;

  # With forceSSL, the NixOS module puts a virtual host's extraConfig in its HTTPS server block
  # only, not in the port 80 one that serves /.well-known/acme-challenge. A location with its own
  # allow/deny rules would replace these, so none have any.
  homeOnly = ''
    allow 127.0.0.1;
    allow ::1;
    allow ${secrets.network.ipv4};
    allow ${secrets.network.ipv6};
    allow fe80::/10;
    deny all;
  '';
in
{
  options.sites = {
    zone = mkOption {
      type = types.str;
      description = "DNS zone of the NAS's names (at GoDaddy, records kept by modules/ddns/).";
    };
    hosts = mkOption {
      description = "The NAS's sites, by module: the name of each in the zone, and who may reach it.";
      type = types.attrsOf (
        types.submodule (
          { name, config, ... }:
          {
            options = {
              name = mkOption {
                type = types.str;
                default = name;
                description = "Label in the zone; the attribute name by default.";
              };
              fqdn = mkOption {
                type = types.str;
                readOnly = true;
                default = "${config.name}.${cfg.zone}";
                description = "Full name, to use for the nginx virtual host and the app's own URL.";
              };
              public = mkOption {
                type = types.bool;
                default = false;
                description = "Reachable from the internet; otherwise from the home network only.";
              };
            };
          }
        )
      );
    };
  };

  config = {
    sites = {
      zone = "acelpb.com";
      hosts = {
        # Public, over IPv6 and IPv4 (the box forwards TCP 80 and 443 to the NAS).
        nextcloud = {
          name = "cloud";
          public = true;
        };
        collabora.public = true; # modules/collabora.nix
        # Public on purpose: a reboot while away must not wait until coming home.
        unlock.public = true; # modules/tank-unlock/
        grafana = { }; # modules/monitoring.nix
        media = { }; # modules/media.nix
      };
    };

    services.nginx = {
      enable = true;
      recommendedTlsSettings = true;
      recommendedOptimisation = true;
      recommendedGzipSettings = true;

      virtualHosts = {
        "_" = {
          default = true;
          rejectSSL = true;
          locations."/".return = "301 https://$host$request_uri";
        };
      }
      // lib.mapAttrs' (_: site: lib.nameValuePair site.fqdn { extraConfig = homeOnly; }) (
        lib.filterAttrs (_: site: !site.public) cfg.hosts
      );
    };

    # Certificates use HTTP-01 on port 80, over IPv6 (the names point at the NAS's public IPv6).
    security.acme = {
      acceptTerms = true;
      defaults.email = secrets.acmeEmail;
    };

    networking.firewall.allowedTCPPorts = [
      80
      443
    ];
  };
}
