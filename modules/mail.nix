{ config, ... }:
let
  release = "nixos-26.11";
in
{

  imports = [
    (builtins.fetchTarball {

      url = "https://gitlab.com/simple-nixos-mailserver/nixos-mailserver/-/archive/${release}/nixos-mailserver-${release}.tar.gz";
      sha256 = "00h7crk5c651ih2vhvbp8kbil05akkkp2jg33ddykciagli97nxf";
    })
  ];

  config = {

    # The mail server needs a local caching, DNSSEC-validating resolver (for rspamd and DANE).
    # Up to 26.05 the mailserver module started kresd itself; since 26.11 we bring our own.
    # resolveLocalQueries (on by default) points /etc/resolv.conf at it.
    services.unbound.enable = true;

    mailserver = {
      stateVersion = 5;
      enable = true;
      fqdn = "acelpb.com";
      domains = [ "acelpb.com" ];
      # Accounts are defined in distant-secret.nix.

      # Use the Let's Encrypt certificate of the acelpb.com virtual host (normandy.nix).
      x509.useACMEHost = config.mailserver.fqdn;

      # A new selector makes the server generate a new key (2048-bit by default).
      # Publish it in DNS as <selector>._domainkey.acelpb.com.
      dkim.defaults.selector = "mail2026";

      listeners = {
        # IMAP and POP3
        imap.enable = true;
        pop3.enable = false;
        imaps.enable = true;
        pop3s.enable = true;

        # ManageSieve. Since 26.11 it uses implicit TLS on port 4190, not STARTTLS.
        manageSieve.enable = true;
      };

      # whether to scan inbound emails for viruses (note that this requires at least
      # 1 Gb RAM for the server. Without virus scanning 256 MB RAM should be plenty)
      virusScanning = true;
    };

    # Ban addresses that keep failing mail logins, for longer each time they come back.
    # fail2ban itself is enabled in distant-secret.nix.
    services.fail2ban.bantime-increment.enable = true;
    services.fail2ban.jails = {
      postfix-sasl.settings = {
        enabled = true;
        filter = "postfix[mode=auth]";
        maxretry = 5;
      };
      dovecot.settings = {
        enabled = true;
        filter = "dovecot[mode=aggressive]";
        maxretry = 5;
      };
      # Bots that try to send spam through the server ("Relay access denied") and SMTP scanners.
      # Most come from one address only once, so this mainly stops the ones that keep trying.
      postfix.settings = {
        enabled = true;
        filter = "postfix[mode=normal]";
        maxretry = 3;
        findtime = "1d";
        bantime = "1d";
      };
    };

  };

}
