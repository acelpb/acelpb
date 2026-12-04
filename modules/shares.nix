# Network shares: tank/data and the Seagate drive, over SMB (Mac + Windows friendly).
# The mounts themselves are in hardware/disks.nix.
{ secrets, ... }:
{
  services.samba = {
    enable = true;
    openFirewall = true;
    settings = {
      global = {
        "server string" = "acelpb";
        "netbios name" = "acelpb";
        "security" = "user";
        "map to guest" = "never";
        "server min protocol" = "SMB3";
        # LAN only: home IPv4 range, loopback, IPv6 link-local and the home /64 prefix.
        "hosts allow" = "${secrets.network.ipv4} 127.0.0.1 ::1 fe80::/10 ${secrets.network.ipv6}";
        "hosts deny" = "0.0.0.0/0 ::/0";
        # Better behaviour with macOS Finder
        "vfs objects" = "catia fruit streams_xattr";
        "fruit:metadata" = "stream";
        "fruit:model" = "MacSamba";
        "fruit:posix_rename" = "yes";
        "fruit:zero_file_id" = "yes";
        "fruit:nfs_aces" = "no";
      };
      data = {
        path = "/srv/data";
        browseable = "yes";
        "read only" = "no";
        "valid users" = secrets.user;
        "force user" = secrets.user;
        "force group" = "users";
        "create mask" = "0664";
        "directory mask" = "0775";
      };
      seagate = {
        path = "/srv/seagate";
        browseable = "yes";
        "read only" = "no";
        "valid users" = secrets.user;
        "force user" = secrets.user;
        "force group" = "users";
      };
    };
  };

  # Discovery: Windows (WS-Discovery) and macOS (Bonjour, shows "acelpb" in Finder sidebar)
  services.samba-wsdd = {
    enable = true;
    openFirewall = true;
  };
  services.avahi = {
    enable = true;
    nssmdns4 = true;
    openFirewall = true;
    # Announce the NAS (acelpb.local) and the services Samba registers for macOS.
    settings.publish = {
      disable-publishing = false;
      disable-user-service-publishing = false;
      publish-addresses = true;
    };
  };
}
