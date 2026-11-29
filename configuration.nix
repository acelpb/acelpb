{ pkgs, secrets, ... }:
{
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  # Hardware watchdog left on by the UGREEN firmware: let systemd keep it fed.
  boot.kernelModules = [ "it87_wdt" ];
  systemd.settings.Manager.RuntimeWatchdogSec = "30s";
  # Keep the default (LTS) kernel: ZFS is an out-of-tree module and may not
  # support linuxPackages_latest. The it87_wdt fix is confirmed working on it.

  # ZFS: pool "tank" (mirror of the two WD40EZRZ, former QNAP disks), encrypted with a key file on the SSD.
  boot.supportedFilesystems = [ "zfs" ];
  boot.zfs.forceImportRoot = false;
  boot.zfs.extraPools = [ "tank" ];
  services.zfs.autoScrub.enable = true;
  services.zfs.trim.enable = true;

  networking.hostName = "acelpb";
  networking.hostId = "8425e349"; # required by ZFS; must not change once the pool exists
  networking.useNetworkd = true; # DHCP on both NICs
  # Cabled NIC: same as the default DHCP unit, plus a fixed IPv6 suffix so the public address
  # stays <ISP prefix>:<token>, which the AAAA record for local.acelpb.com points to.
  systemd.network.networks."30-enp4s0" = {
    matchConfig.Name = "enp4s0";
    networkConfig = {
      DHCP = "yes";
      IPv6PrivacyExtensions = "kernel";
    };
    ipv6AcceptRAConfig.Token = "static:${secrets.network.ipv6Token}";
    # The hostname comes from networking.hostName, not from the box: by default networkd applies
    # the name the DHCP server sends (that is how the NAS ran as "nas", the name of its
    # reservation in the box).
    dhcpV4Config.UseHostname = false;
  };
  time.timeZone = "Europe/Brussels";

  users.users.${secrets.user} = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
    openssh.authorizedKeys.keys = secrets.sshKeys;
  };
  users.users.root.openssh.authorizedKeys.keys = secrets.sshKeys; # deploys from the Mac (nixos-rebuild --target-host)

  services.openssh = {
    enable = true;
    settings.PasswordAuthentication = false;
    settings.PermitRootLogin = "prohibit-password";
  };

  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];

  environment.systemPackages = with pkgs; [
    smartmontools
    lm_sensors
    git
    rsync
    tmux
    pv
  ];

  system.stateVersion = "26.05"; # never change after install
}
