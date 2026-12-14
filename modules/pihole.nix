# Network-wide ad blocking ("pi-hole" in the broad sense) with Blocky, through the native NixOS
# module (services.blocky). Everything is declared here: lists, upstreams, allowlists. Blocky
# keeps no state, refreshes its lists by itself, exposes Prometheus metrics (Grafana dashboard
# "blocky") and logs each query to the journal, which Alloy ships to Loki.
#
# Clients find it through the Proximus box:
# - DHCPv4 "Serveur(s) DNSv4": secrets.network.dnsAddress, a fixed address outside the box's DHCP
#   pool that the NAS takes in addition to its DHCP lease.
# - IPv6 RA "Serveur(s) DNSv6": the NAS's public IPv6 (<ISP prefix> + ipv6Token). It changes with
#   the ISP prefix, like secrets.network.ipv6.
#
# The NAS itself keeps resolving through systemd-resolved, so its own DNS (ACME, DDNS, updates)
# still works if Blocky is down.
{
  config,
  lib,
  pkgs,
  secrets,
  ...
}:
let
  inherit (secrets) network;
  prefixLength = lib.last (lib.splitString "/" network.ipv4);
  # "2001:db8:1:2::/64" + "::10" -> "2001:db8:1:2::10", the address set by the networkd token.
  publicIPv6 = lib.head (lib.splitString "::/" network.ipv6) + network.ipv6Token;
  httpPort = 4000;

  dashboard = pkgs.runCommand "blocky-dashboard.json" { } ''
    # Grafana only fills in __inputs when a dashboard is imported by hand, not when provisioned.
    substitute ${
      pkgs.fetchurl {
        # "blocky", grafana.com dashboard 13768, revision 8. The rate-limit and Redis panels stay
        # empty: those metrics are newer than Blocky 0.29, and unused here anyway.
        name = "blocky-13768-8.json";
        url = "https://grafana.com/api/dashboards/13768/revisions/8/download";
        hash = "sha256-gwPOcnVC7BXTlhOCRvENAXZfGdQGVCPEUrLCl4ASkVE=";
      }
    } $out \
      --replace-fail '${"$"}{DS_PROMETHEUS}' prometheus \
      --replace-fail '${"$"}{VAR_BLOCKY_URL}' https://${config.sites.hosts.grafana.fqdn}/blocky
  '';
in
{
  systemd.network.networks."30-enp4s0" = {
    # Fixed address for DNS, next to the DHCP lease, so the box can hand it out.
    address = [ "${network.dnsAddress}/${prefixLength}" ];
    # The box now hands out this NAS as DNS server. Ignore that, so the NAS keeps resolving through
    # systemd-resolved (Quad9 over TLS, configuration.nix) and does not depend on its own Blocky.
    # (IPv4 is fixed, without DHCPv4: configuration.nix.)
    dhcpV6Config.UseDNS = false;
    ipv6AcceptRAConfig.UseDNS = false;
  };

  # Blocky binds its addresses at start and (unlike Pi-hole) cannot wait for them: the public IPv6
  # comes from the router advertisement, often after Blocky has started. Allowing binds to
  # addresses the NAS does not have (yet) avoids a failed start.
  boot.kernel.sysctl = {
    "net.ipv4.ip_nonlocal_bind" = 1;
    "net.ipv6.ip_nonlocal_bind" = 1;
  };

  services.blocky = {
    enable = true;
    settings = {
      ports = {
        # Specific addresses only: systemd-resolved already listens on 127.0.0.53:53.
        dns = [
          "${network.dnsAddress}:53"
          "[${publicIPv6}]:53"
          "127.0.0.1:53"
          "[::1]:53"
        ];
        # Metrics and API. Only the blocking on/off endpoints are reachable from the LAN, below.
        http = "127.0.0.1:${toString httpPort}";
      };

      upstreams = {
        # Quad9: non-profit, no logging of client IPs, validates DNSSEC. Over DNS-over-TLS, so the
        # ISP does not see the names looked up. #dns.quad9.net is the certificate name to check
        # (Blocky upstream format: [net:]host[:port][/path][#commonName]).
        groups.default = map (ip: "tcp-tls:${ip}:853#dns.quad9.net") [
          "9.9.9.9"
          "149.112.112.112"
          "[2620:fe::fe]"
          "[2620:fe::9]"
        ];
        # Start answering at once, even if Quad9 is unreachable at boot.
        init.strategy = "fast";
      };

      blocking = {
        # StevenBlack's lists (https://github.com/StevenBlack/hosts): the unified hosts (ads,
        # trackers, malware) and its extensions, each alone ("<name>-only"). One group per list,
        # so the query log says which list blocked a name.
        denylists =
          let
            stevenBlack = path: [ "https://raw.githubusercontent.com/StevenBlack/hosts/master/${path}" ];
          in
          {
            ads = stevenBlack "hosts";
            porn = stevenBlack "alternates/porn-only/hosts";
            gambling = stevenBlack "alternates/gambling-only/hosts";
            fakenews = stevenBlack "alternates/fakenews-only/hosts";
          };
        # Domains to never block go here, e.g. allowlists.ads = [ "example.com" ] (inline
        # entries are accepted next to URLs).
        clientGroupsBlock.default = [
          "ads"
          "porn"
          "gambling"
          "fakenews"
        ];
        # Download the lists in the background: DNS works from the first second, blocking a
        # moment later. Lists are refreshed every 4 hours (loading.refreshPeriod default).
        loading.strategy = "fast";
      };

      # Sites on the NAS (sites.hosts, modules/web.nix): answer with the NAS's own addresses, so
      # LAN devices reach them directly, also over IPv4 (no hairpin through the box).
      customDNS.mapping = lib.genAttrs (map (site: site.fqdn) (lib.attrValues config.sites.hosts)) (
        _: "${secrets.network.nasAddress},${publicIPv6}"
      );

      # The box (the DHCP server) knows the device names, under the domain "home" it hands out
      # as search domain: "laptop.home", or just "laptop". Reverse lookups for private addresses
      # go there too; Blocky uses the same names in metrics and the query log. Never map
      # "local": that is mDNS, answered by the devices themselves.
      conditional.mapping = {
        home = network.router;
        "168.192.in-addr.arpa" = network.router;
      };
      clientLookup.upstream = network.router;

      prometheus.enable = true;
      # One line per query on stdout -> journal -> Loki ({unit="blocky.service"}), kept 90 days.
      queryLog.type = "console";
    };
  };

  services.prometheus.scrapeConfigs = [
    {
      job_name = "blocky";
      static_configs = [ { targets = [ "127.0.0.1:${toString httpPort}" ]; } ];
    }
  ];

  services.grafana.provision.dashboards.settings.providers = [
    {
      name = "dns";
      options.path = pkgs.linkFarm "grafana-dashboards-dns" [
        {
          name = "blocky.json";
          path = dashboard;
        }
      ];
    }
  ];

  # The dashboard's "Blocking control" buttons (a Canvas panel) call Blocky's API from the browser,
  # so it is on Grafana's origin: /api/blocking/ only (status, enable, disable). Blocky's API has no
  # login of its own; on top of the home-network rule of all of Grafana, nginx lets a request
  # through only
  # - from someone logged in to Grafana: it asks Grafana's /api/user with the request's cookies
  #   (200 for a valid session, 401 otherwise), and
  # - with the header X-Grafana-Action: 1, which the Canvas buttons send. A page on another site
  #   cannot add it (no CORS here), nor can a plain link, an <img> or a form: this blocks requests
  #   forged from elsewhere in a logged-in browser.
  services.nginx.virtualHosts.${config.sites.hosts.grafana.fqdn}.locations = {
    "/blocky/api/blocking/" = {
      proxyPass = "http://127.0.0.1:${toString httpPort}/api/blocking/";
      recommendedProxySettings = true;
      extraConfig = ''
        if ($http_x_grafana_action != "1") {
          return 403;
        }
        auth_request /blocky/grafana-session;
      '';
    };
    "= /blocky/grafana-session" = {
      proxyPass = "http://127.0.0.1:${toString config.services.grafana.settings.server.http_port}/api/user";
      extraConfig = ''
        internal;
        proxy_pass_request_body off;
        proxy_set_header Content-Length "";
      '';
    };
  };

  # DNS from the home network only. Port 53 must not be reachable from the internet: the NAS's
  # IPv6 address is public, and an open resolver gets abused for amplification attacks.
  networking.firewall.extraCommands =
    lib.concatMapStrings
      (proto: ''
        iptables -I nixos-fw -p ${proto} --dport 53 -s ${network.ipv4} -j nixos-fw-accept
        ip6tables -I nixos-fw -p ${proto} --dport 53 -s ${network.ipv6} -j nixos-fw-accept
        ip6tables -I nixos-fw -p ${proto} --dport 53 -s fe80::/10 -j nixos-fw-accept
      '')
      [
        "udp"
        "tcp"
      ];
}
