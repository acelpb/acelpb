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
  config,
  pkgs,
  secrets,
  ...
}:
let
  host = config.sites.hosts.media.fqdn; # modules/web.nix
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

  # Jellyfin's logging config, declared instead of the copy it writes on its first start (it never
  # rewrites an existing logging.default.json). The same as its built-in default, except that the
  # console sink starts each line with <N>, the syslog priority of the level: journald reads that
  # prefix (SyslogLevelPrefix, on by default) and drops it, so Jellyfin's errors are errors in the
  # journal and in Grafana. Serilog.Expressions (ExpressionTemplate) ships with Jellyfin 10.11.
  # Not a logging.json override: .NET merges lists by position, so the default sink's
  # outputTemplate would stay next to the formatter. Only the first line of a multi-line
  # exception gets the priority; the journal stores each line as its own entry.
  systemd.tmpfiles.settings.jellyfin-logging."${config.services.jellyfin.configDir}/logging.default.json"."L+".argument =
    toString (
      pkgs.writeText "jellyfin-logging.default.json" (
        builtins.toJSON {
          Serilog = {
            MinimumLevel = {
              Default = "Information";
              Override = {
                Microsoft = "Warning";
                "Microsoft.AspNetCore.DataProtection.KeyManagement.XmlKeyManager" = "Error";
                "Microsoft.AspNetCore.DataProtection.Repositories.EphemeralXmlRepository" = "Error";
                "Microsoft.AspNetCore.StaticFiles.StaticFileMiddleware" = "Error";
                System = "Warning";
              };
            };
            WriteTo = [
              {
                Name = "Console";
                Args.formatter = {
                  type = "Serilog.Templates.ExpressionTemplate, Serilog.Expressions";
                  # No timestamp: the journal has its own.
                  template =
                    "{#if @l = 'Fatal'}<2>{#else if @l = 'Error'}<3>{#else if @l = 'Warning'}<4>"
                    + "{#else if @l = 'Information'}<6>{#else}<7>{#end}"
                    + "[{@l:u3}] [{ThreadId}] {SourceContext}: {@m}\n{@x}";
                };
              }
              {
                Name = "Async";
                Args.configure = [
                  {
                    Name = "File";
                    Args = {
                      path = "%JELLYFIN_LOG_DIR%//log_.log";
                      rollingInterval = "Day";
                      retainedFileCountLimit = 3;
                      rollOnFileSizeLimit = true;
                      fileSizeLimitBytes = 100000000;
                      outputTemplate = "[{Timestamp:yyyy-MM-dd HH:mm:ss.fff zzz}] [{Level:u3}] [{ThreadId}] {SourceContext}: {Message}{NewLine}{Exception}";
                    };
                  }
                ];
              }
            ];
            Enrich = [
              "FromLogContext"
              "WithThreadId"
            ];
          };
        }
      )
    );

  # The module's ProtectSystem = true makes /usr and /boot read-only only, but keep the library
  # explicitly writable: the OpenSubtitles plugin saves subtitles next to the videos. (A
  # ReadOnlyPaths on /srv/media made every download fail.) The files are group-writable (media).
  systemd.services.jellyfin.serviceConfig.ReadWritePaths = [ "${mediaDir}/library" ];

  tankUnlock = {
    dataUnits.jellyfin = mediaDir;
    startAfterUnlock = [ "jellyfin.service" ];
  };

  # Home network only: sites.hosts.media in modules/web.nix.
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
        # Streams: no buffering to disk, no timeout while paused.
        proxy_buffering off;
        proxy_read_timeout 1h;
      '';
    };
  };
}
