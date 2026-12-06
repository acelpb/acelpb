{
  lib,
  pkgs,
  secrets,
  ...
}:
let
  prefixLength = lib.last (lib.splitString "/" secrets.network.ipv4);
in
{
  # Boot loader: modules/boot.nix.

  # Hardware watchdog left on by the UGREEN firmware: let systemd keep it fed.
  boot.kernelModules = [ "it87_wdt" ];
  systemd.settings.Manager.RuntimeWatchdogSec = "30s";
  # Keep the default (LTS) kernel: ZFS is an out-of-tree module and may not
  # support linuxPackages_latest. The it87_wdt fix is confirmed working on it.

  # ZFS: pool "tank" (mirror of the two WD40EZRZ, former QNAP disks), encrypted; its key is not on
  # the NAS (modules/tank-unlock.nix).
  boot.supportedFilesystems = [ "zfs" ];
  boot.zfs.forceImportRoot = false;
  boot.zfs.extraPools = [ "tank" ];
  services.zfs.autoScrub.enable = true;
  services.zfs.trim.enable = true;

  networking.hostName = "acelpb";
  networking.hostId = "8425e349"; # required by ZFS; must not change once the pool exists
  networking.useNetworkd = true; # DHCP on the other NIC (99-ethernet-default-dhcp)
  # Cabled NIC:
  # - IPv4: fixed, the address the box reserves for the NAS anyway, with the box as gateway. Set at
  #   once when the link comes up: with DHCPv4 the NAS had no IPv4 route for the first ~12 s of
  #   every boot (boot of 2026-12-05: ddns-update failed on that). Same values as the initrd
  #   (modules/boot.nix). If the box's network ever changes, update distant-secret.nix.
  # - IPv6: from the box's router advertisements, with a fixed suffix so the public address stays
  #   <ISP prefix>:<token>, which the AAAA records point to.
  systemd.network.networks."30-enp4s0" = {
    matchConfig.Name = "enp4s0";
    address = [ "${secrets.network.nasAddress}/${prefixLength}" ];
    gateway = [ secrets.network.router ];
    networkConfig = {
      DHCP = "ipv6";
      IPv6PrivacyExtensions = "kernel";
    };
    ipv6AcceptRAConfig.Token = "static:${secrets.network.ipv6Token}";
    # The hostname comes from networking.hostName, not from the box: by default networkd applies
    # the name a DHCP server sends (that is how the NAS ran as "nas", the name of its reservation
    # in the box).
    dhcpV6Config.UseHostname = false;
  };
  # mDNS: makes acelpb.local resolve on the home network (Grafana is served there).
  services.avahi = {
    enable = true;
    nssmdns4 = true;
    openFirewall = true;
    settings.publish = {
      disable-publishing = false;
      disable-user-service-publishing = false;
      publish-addresses = true;
    };
  };
  time.timeZone = "Europe/Brussels";

  users.users.${secrets.user} = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
    openssh.authorizedKeys.keys = secrets.sshKeys;
  };
  users.users.root.openssh.authorizedKeys.keys = secrets.sshKeys; # deploys from the Mac (nixos-rebuild --target-host)

  # SSH keys only. PasswordAuthentication alone leaves keyboard-interactive through PAM, which
  # would accept a password if an account ever got one; AuthenticationMethods closes every other
  # method. (The initrd sshd on port 2222 is keys-only too: UsePAM no, in nixpkgs initrd-ssh.nix.)
  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      AuthenticationMethods = "publickey";
      PermitRootLogin = "prohibit-password";
    };
  };

  # The NAS's own DNS: Quad9 over DNS-over-TLS (strict: no fallback to plain DNS), not through its
  # own Blocky (modules/pihole.nix ignores the DNS servers DHCP and RA hand out). LLMNR off: a
  # plaintext name broadcast nothing here needs; mDNS stays for acelpb.local.
  services.resolved.settings.Resolve = {
    DNS = [
      "9.9.9.9#dns.quad9.net"
      "149.112.112.112#dns.quad9.net"
      "2620:fe::fe#dns.quad9.net"
      "2620:fe::9#dns.quad9.net"
    ];
    DNSOverTLS = true;
    LLMNR = false;
  };

  # Time over NTS (authenticated NTP) instead of plain NTP from the ISP's server. chrony replaces
  # systemd-timesyncd (the module turns it off). Servers that support NTS: Netnod, PTB, Cloudflare.
  services.chrony = {
    enable = true;
    enableNTS = true;
    servers = [
      "nts.netnod.se"
      "ptbtime1.ptb.de"
      "time.cloudflare.com"
    ];
  };

  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];
  # Drop generations older than 5 days (nix-collect-garbage keeps the one that was current 5
  # days ago) and their store paths. The boot menu follows on the next deploy.
  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 5d";
  };

  environment.systemPackages = with pkgs; [
    smartmontools
    lm_sensors
    git
    rsync
    tmux
    pv
    # Firmware boot entries and Secure Boot keys (modules/boot.nix).
    efibootmgr
    sbctl
  ];

  system.stateVersion = "26.05"; # never change after install
}
