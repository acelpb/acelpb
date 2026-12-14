# Collabora Online on collabora.acelpb.com (sites.hosts.collabora, modules/web.nix): opens office
# documents from Nextcloud (the richdocuments app, its wopi_url points here). Native NixOS module
# (services.collabora-online); on the VPS it was the collabora/code container.
#
# Public, like Nextcloud: the browser loads the editor from this name directly.
{ config, lib, ... }:
let
  inherit (config.sites.hosts.collabora) fqdn;
  nextcloud = config.sites.hosts.nextcloud.fqdn;
  cfg = config.services.collabora-online;
  # net.listen = "loopback" binds ::1 only (checked with ss on the NAS), not 127.0.0.1.
  upstream = "http://[::1]:${toString cfg.port}";
  occ = lib.getExe config.services.nextcloud.occ;
in
{
  services.collabora-online = {
    enable = true;
    # Only Nextcloud may open documents here (WOPI host check).
    aliasGroups = [ { host = "https://${nextcloud}:443"; } ];
    settings = {
      server_name = fqdn;
      # nginx terminates TLS; coolwsd listens on loopback in plain HTTP.
      ssl = {
        enable = false;
        termination = true;
      };
      net = {
        listen = "loopback";
        # Hosts a document may pull data from: =WEBSERVICE(), external cell references, linked
        # images and HTML. The default is localhost and every private range, i.e. Loki,
        # Prometheus and Blocky's API on 127.0.0.1 and the whole LAN, for anyone who can edit a
        # document. Never empty: with no list LibreOffice allows every host (HostFilter). A
        # shorter list does not replace the defaults either: coolwsd keeps its built-in
        # host[1]..host[13] underneath and reads indexes until one is missing, so every index is
        # filled (empty entries are skipped). "nothing.invalid" never resolves (RFC 6761).
        lok_allow.host = [ "nothing\\.invalid" ] ++ lib.replicate 13 "";
        # Also a data source (coolwsd adds post_allow hosts to the list above). Only nginx, on
        # ::1, needs to POST here (/cool/convert-to for Nextcloud's previews). Indexes 0..12.
        post_allow.host = [ "::1" ] ++ lib.replicate 12 "";
      };
      # On by default (coolwsd.xml). Not needed, and it would be a login prompt on the internet.
      admin_console.enable = false;
      allow_update_popup = false;
    };
  };

  # coolwsd also adds the WOPI hosts (cloud.acelpb.com, which resolves to loopback here) to the
  # data sources, matched by name only, on any port: that would still reach 127.0.0.1:3100 and
  # the like. So at the network level, the cool user may only open connections to loopback on
  # 443 (nginx: Nextcloud's WOPI endpoints), nothing else on the NAS, the LAN or the internet.
  # Replies on connections nginx opens to coolwsd are let through (ESTABLISHED).
  networking.firewall.extraCommands = ''
    ip46tables -N cool-egress 2>/dev/null || true
    ip46tables -F cool-egress
    ip46tables -D OUTPUT -m owner --uid-owner cool -j cool-egress 2>/dev/null || true
    ip46tables -A OUTPUT -m owner --uid-owner cool -j cool-egress
    ip46tables -A cool-egress -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
    ip46tables -A cool-egress -o lo -p tcp --dport 443 -j RETURN
    ip46tables -A cool-egress -j REJECT
  '';
  networking.firewall.extraStopCommands = ''
    ip46tables -D OUTPUT -m owner --uid-owner cool -j cool-egress 2>/dev/null || true
    ip46tables -F cool-egress 2>/dev/null || true
    ip46tables -X cool-egress 2>/dev/null || true
  '';

  # The module sets no sandbox (systemd-analyze security: 9.2 UNSAFE), and coolwsd parses
  # documents from the internet. What its own per-document jails still allow: they use mount and
  # user namespaces (mount_namespaces, no setcap binaries), so no RestrictNamespaces, PrivateUsers,
  # SystemCallFilter (@mount) or CapabilityBoundingSet here.
  systemd.services.coolwsd.serviceConfig = {
    NoNewPrivileges = true;
    ProtectSystem = "strict"; # /var/lib/cool stays writable (StateDirectory)
    ProtectHome = true;
    PrivateTmp = true;
    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectKernelLogs = true;
    ProtectControlGroups = true;
    ProtectClock = true;
    ProtectHostname = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    LockPersonality = true;
    SystemCallArchitectures = "native";
    RestrictAddressFamilies = [
      "AF_UNIX"
      "AF_INET"
      "AF_INET6"
      "AF_NETLINK"
    ];
    # Loopback only, as above; the firewall rule narrows it to port 443.
    IPAddressAllow = "localhost";
    IPAddressDeny = "any";
  };

  # Nextcloud asks Collabora for document previews (/cool/convert-to) through this name: over
  # loopback, so nginx sees 127.0.0.1 or ::1, the only addresses allowed to convert. coolwsd's
  # own check (net.post_allow) cannot help: every request reaches it from nginx on ::1.
  networking.hosts = {
    "127.0.0.1" = [ fqdn ];
    "::1" = [ fqdn ];
  };

  # Nextcloud's side (the richdocuments app), set at every start of nextcloud-setup instead of by
  # hand in the admin page. wopi_url: where Nextcloud reaches Collabora (over loopback, through
  # /etc/hosts above); public_wopi_url: where browsers load the editor. wopi_allowlist: the only
  # addresses that may call Nextcloud's WOPI endpoints (read and save files). Collabora calls back
  # through cloud.acelpb.com, which also points to loopback (notify_push.bendDomainToLocalhost).
  # Empty would let any address in with a document's access token, which the browser holds too;
  # Collabora's signed requests (WOPI proof) would also stop that, but the NixOS package cannot
  # load a proof key (coolwsd looks for it inside its read-only store path).
  systemd.services.nextcloud-setup.script = lib.mkAfter ''
    ${occ} config:app:set richdocuments wopi_url --value="https://${fqdn}/"
    ${occ} config:app:set richdocuments public_wopi_url --value="https://${fqdn}"
    ${occ} config:app:set richdocuments wopi_allowlist --value="127.0.0.1,::1"
  '';

  # Shared nginx, Let's Encrypt and firewall settings: modules/web.nix.
  # Only the paths Collabora's own proxy documentation lists (Proxy_settings, nginx with SSL
  # termination; etc/nginx/coolwsd.conf in its source), not a catch-all: coolwsd answers more,
  # e.g. /hosting/wopiAccessCheck, which makes it connect to a URL given in the request.
  services.nginx.virtualHosts.${fqdn} = {
    enableACME = true;
    forceSSL = true;
    # Image upload and "insert" in the editor (nginx's default is 10 MB).
    extraConfig = "client_max_body_size 30m;";
    locations =
      let
        proxied = {
          proxyPass = upstream;
          recommendedProxySettings = true; # Host, X-Forwarded-For and the like
        };
      in
      {
        # Static files of the editor.
        "^~ /browser" = proxied;
        # WOPI discovery and capabilities (read by Nextcloud).
        "^~ /hosting/discovery" = proxied;
        "^~ /hosting/capabilities" = proxied;
        # Document websocket, downloads, presentations and image upload. A plain prefix, not ^~
        # as in the documentation: ^~ would skip the regex locations below.
        "/cool/" = proxied // {
          proxyWebsockets = true;
          extraConfig = "proxy_read_timeout 36000s;";
        };
        # Every upload-and-convert endpoint (the names in coolwsd 25.04), under its current and
        # its old (lool) prefix: the NAS itself only. Otherwise anyone can make LibreOffice parse
        # files.
        "~* ^/(cool|lool)/(convert-to|get-thumbnail|extract-link-targets|extract-document-structure|transform-document-structure|render-search-result)" =
          {
            proxyPass = upstream;
            # No X-Forwarded-For here (so no recommendedProxySettings): coolwsd checks every
            # address in it against net.post_allow, which holds only ::1, and refused Nextcloud's
            # conversions when it reached nginx over 127.0.0.1. nginx is the gate for these paths.
            extraConfig = ''
              allow 127.0.0.1;
              allow ::1;
              deny all;
              proxy_set_header Host $host;
            '';
          };
        # Admin console: turned off above, and not exposed either.
        "~* ^/(cool|lool)/(adminws|getMetrics)".return = "403";
        "^~ /browser/dist/admin/".return = "403";
        # An editor has nothing to index.
        "= /robots.txt".extraConfig = ''
          default_type text/plain;
          return 200 "User-agent: *\nDisallow: /\n";
        '';
        # Everything else stays inside nginx.
        "/".return = "404";
      };
  };
}
