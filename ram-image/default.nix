# RAM-only NixOS, for work on the system SSD without a USB stick or a screen.
#
# Built on the NAS (`make ram-image`) and started from the running system with kexec: the kernel
# is replaced in place, the whole system lives in RAM and nothing on the SSD is mounted. Reboot
# to go back to the installed system (Limine starts it as usual). Used on 2026-12-05, before
# Secure Boot was enforced; untested since (kexec of an unsigned kernel may be refused).
#
# On the NAS:  /root/ram-image/kexec-boot
# Then:        ssh -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no root@<nasAddress>
# (the RAM system makes new SSH host keys on every start), and `touch /run/stay` within 15
# minutes, or it reboots back to the installed system.
{
  config,
  lib,
  modulesPath,
  pkgs,
  secrets,
  ...
}:
let
  inherit (secrets) network;
  prefixLength = lib.last (lib.splitString "/" network.ipv4);
  inherit (config.system.build) netbootRamdisk kernel toplevel;

  # Like nixpkgs' system.build.kexecScript, but through `systemctl kexec`, which stops the
  # services and unmounts the disks first; nixpkgs' script runs `kexec -e` straight away.
  start = pkgs.writeShellScript "kexec-boot" ''
    set -euo pipefail
    ${pkgs.kexec-tools}/bin/kexec --load ${kernel}/${config.system.boot.loader.kernelFile} \
      --initrd=${netbootRamdisk}/initrd \
      --command-line "init=${toplevel}/init ${toString config.boot.kernelParams}"
    systemctl kexec
  '';
in
{
  # `make ram-image` builds this: /root/ram-image/kexec-boot on the NAS.
  system.build.ramImage = pkgs.linkFarm "acelpb-ram-image" [
    {
      name = "kexec-boot";
      path = start;
    }
  ];

  imports = [ "${modulesPath}/installer/netboot/netboot-minimal.nix" ];

  networking.hostName = "acelpb-ram";
  networking.hostId = "8425e349"; # same as the installed system, so ZFS can import tank if needed
  boot.zfs.forceImportRoot = false; # no root pool here; the 26.11 default, set to silence a warning

  # The firmware watchdog keeps running across kexec: it must stay fed, or the NAS resets in the
  # middle of the work (see README, Watchdog).
  boot.kernelModules = [ "it87_wdt" ];
  systemd.settings.Manager.RuntimeWatchdogSec = "30s";

  # Same address as the installed system, set statically so it does not depend on DHCP.
  # IPv4 only: with IPv6 the RAM system takes public addresses and SSH answers from the internet
  # (seen in the first rehearsal, 2026-12-05).
  networking.enableIPv6 = false;
  networking.useDHCP = false;
  networking.useNetworkd = true;
  systemd.network.networks."30-enp4s0" = {
    matchConfig.Name = "enp4s0";
    address = [ "${network.nasAddress}/${prefixLength}" ];
    gateway = [ network.router ];
    dns = [ network.router ];
  };
  # Fallback in case the interface name differs in this system: DHCP on any other wired NIC.
  systemd.network.networks."40-other-ethernet" = {
    matchConfig.Type = "ether";
    networkConfig.DHCP = "yes";
  };

  # Without a screen, an unreachable RAM system could only be left by pulling the power cord.
  # So it reboots into the installed system after 15 minutes, unless someone got in over SSH
  # and ran `touch /run/stay`.
  systemd.timers.leave-ram-system = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnBootSec = "15min";
  };
  systemd.services.leave-ram-system = {
    description = "Reboot to the installed system unless /run/stay exists";
    unitConfig.ConditionPathExists = "!/run/stay";
    serviceConfig.Type = "oneshot";
    script = "systemctl reboot";
  };

  # SSH with keys only. The installer profile lets root and "nixos" in with an empty password.
  users.users.root = {
    openssh.authorizedKeys.keys = secrets.sshKeys;
    initialHashedPassword = lib.mkForce "!";
  };
  users.users.nixos.initialHashedPassword = lib.mkForce "!";
  services.openssh.settings = {
    PermitRootLogin = lib.mkForce "prohibit-password";
    PasswordAuthentication = false;
    KbdInteractiveAuthentication = false;
  };

  environment.systemPackages = with pkgs; [
    cryptsetup
    e2fsprogs
    efibootmgr
    sbctl
  ];

  system.stateVersion = "26.05";
}
