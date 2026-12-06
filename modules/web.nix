# nginx, shared by every site on the NAS (Nextcloud, Grafana): TLS settings, Let's Encrypt, and a
# catch-all so plain HTTP is never served.
#
# - Port 80 only redirects to https:// (each site with forceSSL, and the catch-all below for any
#   other name or a bare IP). The only exception is /.well-known/acme-challenge, which Let's
#   Encrypt must reach over HTTP.
# - Port 443 with a name the NAS has no site for: the TLS handshake is refused, so no certificate
#   (and no site name) is shown to scanners.
{ secrets, ... }:
{
  services.nginx = {
    enable = true;
    recommendedTlsSettings = true;
    recommendedOptimisation = true;
    recommendedGzipSettings = true;

    virtualHosts."_" = {
      default = true;
      rejectSSL = true;
      locations."/".return = "301 https://$host$request_uri";
    };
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
}
