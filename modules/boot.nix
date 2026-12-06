# Boot loader, Secure Boot and SSH into the initrd.
#
# Limine, the boot loader nixpkgs supports for Secure Boot (boot.loader.limine.secureBoot): the
# Limine binary is signed with our own keys (sbctl, in /var/lib/sbctl on the encrypted SSD), its
# config is enrolled into that signed binary, and the config holds BLAKE2b hashes of every kernel
# and initrd. So the firmware only starts our Limine, and Limine only starts our kernels.
#
# Unlike systemd-boot, Limine has no boot counting: a generation that does not boot means
# finding a screen. Test changes with `nixos-rebuild test` before they reach the boot loader.
{ lib, secrets, ... }:
let
  prefixLength = lib.last (lib.splitString "/" secrets.network.ipv4);
in
{
  boot.loader.limine = {
    enable = true;
    efiSupport = true;
    # Otherwise anyone at the console can boot with init=/bin/sh.
    enableEditor = false;
    # Required by secureBoot.enable; on before it, so they are tested on their own first.
    enrollConfig = true; # the config's hash goes into the Limine binary
    panicOnChecksumMismatch = true; # a kernel or initrd whose hash does not match is not booted
    # Sign Limine with the keys in /var/lib/sbctl (created with `sbctl create-keys` on
    # 2026-12-05, copy in /srv/ssd-backup/sbctl-keys on tank). Losing them means the boot loader
    # can no longer be updated without the firmware setup menu.
    secureBoot.enable = true;
  };
  # This AMI firmware keeps its own boot priority and puts entries written from Linux back at the
  # end (seen 2026-12-05). So Limine goes to the fallback path \EFI\BOOT\BOOTX64.EFI, which the
  # firmware's "UEFI OS" entry starts, and no other boot loader stays on the ESP.
  # (efiInstallAsRemovable follows from this.)
  boot.loader.efi.canTouchEfiVariables = false;

  # Record the SSD's volume key in PCR 15 after unlocking (tpm2-measure-pcr=yes in
  # hardware/disks.nix), so the TPM key, bound to PCR 15 being empty, cannot be unsealed again
  # later. systemd only measures when booted through its own systemd-stub, which Limine is not,
  # unless told to: systemd.tpm2_measured_os= (kernel-command-line(7), since v261). An environment
  # variable on systemd-cryptsetup alone is not enough: since v262 it hands the measurement to
  # systemd-pcrextend.socket, which has ConditionSecurity=measured-os (boot of 2026-12-05:
  # "Could not extend PCR: No such file or directory"). The command line is in limine.conf, whose
  # hash is enrolled in the signed Limine, so it cannot be dropped at the boot menu.
  boot.kernelParams = [ "systemd.tpm2_measured_os=1" ];

  # SSH into the initrd, to type the SSD passphrase from another machine (no screen on the
  # NAS): port 2222, then `systemd-tty-ask-password-agent`. Proven by a rehearsal on 2026-12-05.
  # The host key is generated on the NAS (/etc/secrets/initrd) and appended to the initrd when
  # the boot loader is installed, so it never enters the Nix store. It does sit on the
  # unencrypted ESP, which is why it is not the regular host key.
  boot.initrd = {
    availableKernelModules = [ "igc" ]; # enp4s0
    # The initrd can wait for minutes for the passphrase: keep the watchdog fed there too.
    kernelModules = [ "it87_wdt" ];
    systemd.settings.Manager.RuntimeWatchdogSec = "30s";

    network = {
      enable = true;
      ssh = {
        enable = true;
        port = 2222;
        authorizedKeys = secrets.sshKeys;
        hostKeys = [ "/etc/secrets/initrd/ssh_host_ed25519_key" ];
      };
    };
    # Fixed LAN address, IPv4 only: the initrd must not take a public IPv6 address.
    systemd.network = {
      enable = true;
      networks."30-enp4s0" = {
        matchConfig.Name = "enp4s0";
        address = [ "${secrets.network.nasAddress}/${prefixLength}" ];
        gateway = [ secrets.network.router ];
        networkConfig = {
          IPv6AcceptRA = false;
          LinkLocalAddressing = "no";
        };
      };
    };
  };
}
