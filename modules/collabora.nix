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
      net.listen = "loopback";
      # On by default (coolwsd.xml). Not needed, and it would be a login prompt on the internet.
      admin_console.enable = false;
    };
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
  services.nginx.virtualHosts.${fqdn} = {
    enableACME = true;
    forceSSL = true;
    locations = {
      # Editor, WOPI discovery, capabilities and the document websocket.
      "/" = {
        proxyPass = upstream;
        proxyWebsockets = true;
        recommendedProxySettings = true; # Host, X-Forwarded-For and the like
        extraConfig = ''
          proxy_read_timeout 36000s;
        '';
      };
      # Every upload-and-convert endpoint (the names in coolwsd 25.04), under its current and its
      # old (lool) prefix: the NAS itself only. Otherwise anyone can make LibreOffice parse files.
      "~* ^/(cool|lool)/(convert-to|get-thumbnail|extract-link-targets|extract-document-structure|transform-document-structure|render-search-result)" =
        {
          proxyPass = upstream;
          recommendedProxySettings = true;
          extraConfig = ''
            allow 127.0.0.1;
            allow ::1;
            deny all;
          '';
        };
      # Admin console: turned off above, and not exposed either.
      "~* ^/(cool|lool)/(adminws|getMetrics)".return = "403";
      "^~ /browser/dist/admin/".return = "403";
    };
  };
}
