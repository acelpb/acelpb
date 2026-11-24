# Disks and their mounts.
#
# disko: only the internal 128 GB NVMe SSD (the one UGOS shipped on). The data disks (ZFS pool
# "tank") are NOT declared here on purpose: disko only wipes what it is told about.
# Disk ids come from distant-secret.nix.
{ secrets, ... }:
{
  disko.devices.disk.main = {
    type = "disk";
    device = secrets.disks.system;
    content = {
      type = "gpt";
      partitions = {
        ESP = {
          size = "1G";
          type = "EF00";
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = "/boot";
            mountOptions = [ "umask=0077" ];
          };
        };
        root = {
          size = "100%";
          content = {
            type = "filesystem";
            format = "ext4";
            mountpoint = "/";
          };
        };
      };
    };
  };

  # Seagate Backup Plus (NTFS, 931.5G), mounted with the in-kernel ntfs3 driver.
  # uid/gid must match the login user and group users (1000:100).
  # nofail: the NAS still boots normally if the drive is unplugged.
  fileSystems."/srv/seagate" = {
    device = secrets.disks.seagate;
    fsType = "ntfs3";
    options = [
      "nofail"
      "uid=1000"
      "gid=100"
      "umask=0022"
      "x-systemd.device-timeout=10s"
    ];
  };
}
