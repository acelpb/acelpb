# Copy to distant-secret.nix (ignored by git) and fill in. Build and deploy with `path:.`,
# as the Makefile does: a git flake does not see untracked files.
{
  # Login user: SSH login, Grafana admin, owner of the files on /srv/data and /srv/seagate.
  user = "alice";
  # Public keys allowed to log in as that user and as root.
  sshKeys = [ "ssh-ed25519 AAAA... you@your-machine" ];

  network = {
    # Where `make deploy` connects.
    nasAddress = "192.168.1.10";
    # The Proximus box: gateway, DHCP server, DNS for local device names.
    router = "192.168.1.1";
    # Address of the ad-blocking DNS (Blocky): fixed, outside the box's DHCP pool. Give it to
    # clients as DNS server in the box's DHCP settings.
    dnsAddress = "192.168.1.53";
    # Home network ranges: Grafana, DNS and the like accept clients from these only.
    ipv4 = "192.168.1.0/24";
    ipv6 = "2001:db8:1234:5678::/64"; # the home /64, set by the ISP
    # Fixed suffix of the NAS's public IPv6 address (AAAA record of local.acelpb.com).
    ipv6Token = "::10";
  };

  # Let's Encrypt account email (expiry warnings).
  acmeEmail = "a.borsu@gmail.com";

  # Always /dev/disk/by-id or by-uuid paths: sdX letters change between boots.
  disks = {
    # Internal NVMe SSD: disko target. Reinstalling WIPES this disk.
    system = "/dev/disk/by-id/nvme-MODEL_SERIAL";
    # External NTFS drive, mounted on /srv/seagate.
    seagate = "/dev/disk/by-uuid/0123456789ABCDEF";
    # ZFS mirror "tank". Not used by the config, kept for replacements.
    tank = [
      "/dev/disk/by-id/ata-MODEL_SERIAL1"
      "/dev/disk/by-id/ata-MODEL_SERIAL2"
    ];
  };
}
