# Media: Jellyfin, through its native NixOS module, on https://media.acelpb.com from the home
# network only, like Grafana (nginx answers 403 to anyone else). Clients (the Samsung TV app,
# phones, browsers) connect to that address; on the LAN, Blocky answers it with the NAS's own
# addresses (modules/pihole.nix). The public A and AAAA records at GoDaddy are only there for the
# Let's Encrypt check (kept up to date by modules/ddns/).
#
# Files: the dataset tank/media on /srv/media, library in /srv/media/library, one folder per kind
# and language (movies-en, movies-fr, series-en, …), each its own Jellyfin library so that it gets
# metadata in its language. Group "media", setgid directories: the login user adds files over SSH, Jellyfin reads them.
# Jellyfin is skipped while tank is locked and started by the unlock (modules/tank-unlock/). Its own
# state (users, metadata, watch history) is on the SSD, in /var/lib/jellyfin.
#
# After the first deploy (the "media" group exists then), on the NAS:
#   zfs create -o mountpoint=/srv/media -o recordsize=1M tank/media
#   install -d -m 2775 -g media /srv/media /srv/media/library \
#     /srv/media/library/movies-en /srv/media/library/series-en   # and so on
#   systemctl start jellyfin
# Then at once the setup wizard on https://media.acelpb.com (README "Media").
{
  pkgs,
  secrets,
  ...
}:
let
  host = "media.acelpb.com";
  mediaDir = "/srv/media"; # ZFS dataset tank/media
  port = 8096; # Jellyfin's default HTTP port, set in its own network.xml, not by the module
in
{
  users.groups.media.members = [
    secrets.user # adds, sorts and deletes files over SSH
    "jellyfin"
  ];

  services.jellyfin = {
    enable = true;
    # Hardware transcoding on the CPU's Intel iGPU, with Quick Sync (QSV). Written to Jellyfin's
    # encoding.xml on its first start only; later changes in its dashboard are kept
    # (forceEncodingConfig off).
    hardwareAcceleration = {
      enable = true;
      type = "qsv";
      device = "/dev/dri/renderD128";
    };
  };
  # intel-media-driver: VA-API; vpl-gpu-rt: oneVPL, which QSV uses on Gen 12 iGPUs and later.
  hardware.graphics = {
    enable = true;
    extraPackages = with pkgs; [
      intel-media-driver
      vpl-gpu-rt
    ];
  };
  users.groups.render.members = [ "jellyfin" ];

  # The module's ProtectSystem = true makes /usr and /boot read-only only, but keep the library
  # explicitly writable: the OpenSubtitles plugin saves subtitles next to the videos. (A
  # ReadOnlyPaths on /srv/media made every download fail.) The files are group-writable (media).
  systemd.services.jellyfin.serviceConfig.ReadWritePaths = [ "${mediaDir}/library" ];

  tankUnlock = {
    dataUnits.jellyfin = mediaDir;
    startAfterUnlock = [ "jellyfin.service" ];
  };

  # Allow/deny in the location, not the server: Let's Encrypt must reach /.well-known/acme-challenge.
  services.nginx.virtualHosts.${host} = {
    enableACME = true;
    forceSSL = true;
    extraConfig = ''
      add_header Strict-Transport-Security "max-age=31536000" always;
    '';
    locations."/" = {
      proxyPass = "http://127.0.0.1:${toString port}";
      proxyWebsockets = true; # live updates, SyncPlay
      recommendedProxySettings = true;
      extraConfig = ''
        allow 127.0.0.1;
        allow ::1;
        allow ${secrets.network.ipv4};
        allow ${secrets.network.ipv6};
        allow fe80::/10;
        deny all;

        # Streams: no buffering to disk, no timeout while paused.
        proxy_buffering off;
        proxy_read_timeout 1h;
      '';
    };
  };
}
