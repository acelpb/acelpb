# Nextcloud on cloud.acelpb.com (sites.hosts.nextcloud, modules/web.nix), moved here from the
# OVH VPS in December 2026 (README "Nextcloud"). Same apps and settings as it had there; office
# documents open in Collabora (modules/collabora.nix).
#
# Before the first deploy, on the NAS:
#   zfs create -o mountpoint=/srv/nextcloud tank/nextcloud
#   install -d -m 700 /var/lib/secrets
#   (umask 077; cat > /var/lib/secrets/nextcloud-smtp-password)  # cloud@acelpb.com, Enter, Ctrl-D
# Without that file the Nextcloud units do not start (systemd LoadCredential).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.sites.hosts.nextcloud) fqdn;
  dataDir = "/srv/nextcloud"; # ZFS dataset tank/nextcloud: config/ and data/
  occ = lib.getExe config.services.nextcloud.occ;
  sandbox = import ../lib/sandbox.nix;
in
{
  services.nextcloud = {
    enable = true;
    package = pkgs.nextcloud35;
    hostName = fqdn;
    https = true;
    datadir = dataDir;

    configureRedis = true;
    maxUploadSize = "5G";

    # Apps come from Nix only: with the app store as well, `occ upgrade` updates packaged apps
    # from the store and crashes on a redeclared class. Every app enabled in the database must
    # be here or shipped with Nextcloud, or it ends up disabled.
    appstoreEnable = false;
    extraAppsEnable = true;
    extraApps = {
      inherit (config.services.nextcloud.package.packages.apps)
        calendar
        collectives
        contacts
        cospend
        deck
        forms
        groupfolders
        guests
        memories
        news
        polls
        previewgenerator
        quota_warning
        richdocuments
        spreed
        tables
        twofactor_webauthn
        ;
      # Not packaged in nixpkgs. A new release needs a new url, hash and appVersion.
      shopping_list = pkgs.fetchNextcloudApp {
        url = "https://github.com/otherworld-dev/Shopping-List/releases/download/v1.13.1/shopping_list.tar.gz";
        hash = "sha256-yMLJXPkT4pDtIqWrSJ1XngaQyujXuKQLg/9ttOVp/JE=";
        license = "agpl3Plus";
        appName = "shopping_list";
        appVersion = "1.13.1";
      };
    };

    # Desktop and phone clients hear about changes at once instead of polling. The NAS reaches
    # its own name over loopback (/etc/hosts), which also makes localhost a trusted proxy.
    notify_push = {
      enable = true;
      bendDomainToLocalhost = true;
    };

    database.createLocally = true;
    config = {
      dbtype = "pgsql";
    };

    settings = {
      # Straight into the journal with real priorities (php-systemd, added by the module), so
      # Alloy ships it to Loki and Grafana. Nextcloud has one log writer only: Administration →
      # Logging and the "Errors in the log" check read the file log and stay empty.
      log_type = "systemd";
      default_phone_region = "BE";
      maintenance_window_start = 1; # 01:00 UTC: heavy background jobs run at night

      # Mail goes out through the VPS's mail server (it signs with DKIM for acelpb.com), logged
      # in as cloud@acelpb.com on port 465 with TLS from the start (the VPS does not listen on
      # 587). Its IPv4 address, because the VPS's IPv6 does not work (December 2026): with the
      # name, every mail would first wait for the IPv6 attempt to time out. The certificate is
      # for acelpb.com.
      mail_smtpmode = "smtp";
      mail_smtphost = "149.202.40.75";
      mail_smtpport = 465;
      mail_smtpsecure = "ssl";
      mail_smtpauth = true;
      mail_smtpname = "cloud@acelpb.com";
      mail_smtpstreamoptions.ssl.peer_name = "acelpb.com";
      mail_from_address = "cloud";
      mail_domain = "acelpb.com";

      # Thumbnails for photos, iPhone HEIC pictures and videos, capped at 2048 pixels.
      enabledPreviewProviders = [
        "OC\\Preview\\PNG"
        "OC\\Preview\\JPEG"
        "OC\\Preview\\GIF"
        "OC\\Preview\\BMP"
        "OC\\Preview\\XBitmap"
        "OC\\Preview\\Krita"
        "OC\\Preview\\WebP"
        "OC\\Preview\\HEIC"
        "OC\\Preview\\Movie"
        "OC\\Preview\\MarkDown"
        "OC\\Preview\\TXT"
        "OC\\Preview\\OpenDocument"
      ];
      preview_max_x = 2048;
      preview_max_y = 2048;
      preview_ffmpeg_path = "${pkgs.ffmpeg-headless}/bin/ffmpeg";

      # Memories uses the Nix tools, not the ones it ships. Video transcoding stays off, as on
      # the VPS: browsers play phone videos directly.
      "memories.exiftool" = "${pkgs.exiftool}/bin/exiftool";
      "memories.exiftool_no_local" = true;
      "memories.vod.disable" = true;
      "memories.vod.ffmpeg" = "${pkgs.ffmpeg-headless}/bin/ffmpeg";
      "memories.vod.ffprobe" = "${pkgs.ffmpeg-headless}/bin/ffprobe";

      # Deleted files and old versions go after 30 and 90 days, or sooner if space runs out.
      trashbin_retention_obligation = "auto, 30";
      versions_retention_obligation = "auto, 90";
    };
    # Read into config.php at run time (systemd credentials), never in the Nix store. systemd
    # copies the file when a unit starts: after changing it, restart phpfpm-nextcloud.
    secrets.mail_smtppassword = "/var/lib/secrets/nextcloud-smtp-password";

    # The default of 8 MB is nearly full.
    phpOptions."opcache.interned_strings_buffer" = "16";
  };

  # Pin the major version: PostgreSQL data needs a manual upgrade between majors.
  services.postgresql.package = pkgs.postgresql_18;
  # About half the Nextcloud database (908 MB in December 2026) stays in PostgreSQL's own
  # cache; the default is 128 MB. Not the usual 25 % of RAM: the ZFS ARC, Jellyfin and Collabora
  # share the NAS's 8 GB. Changing it restarts PostgreSQL.
  services.postgresql.settings.shared_buffers = "512MB";

  # Thumbnails for new files ahead of time, so galleries load fast (previewgenerator).
  systemd.services.nextcloud-preview-generate = {
    description = "Generate Nextcloud previews for new files";
    after = [ "nextcloud-setup.service" ];
    serviceConfig = {
      Type = "oneshot";
      User = "nextcloud";
      ExecStart = "${occ} preview:pre-generate";
      # occ reads the same secrets as the Nextcloud units; without them it would try systemd-run.
      inherit (config.systemd.services.nextcloud-cron.serviceConfig) LoadCredential;
      Nice = 10;
      IOSchedulingClass = "idle";
    }
    // sandbox.strict
    // {
      ReadWritePaths = [ dataDir ];
      # PHP's PCRE JIT needs writable and executable memory.
      MemoryDenyWriteExecute = false;
      # Nextcloud's own files are group-readable.
      UMask = "0027";
    };
  };
  systemd.timers.nextcloud-preview-generate = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnCalendar = "*:0/15";
  };

  # The data lives on tank: never start before ZFS has mounted it. Without the mount, Nextcloud
  # stops on the missing .ncdata file instead of writing to the system disk.
  systemd.services.nextcloud-setup = {
    after = [ "zfs-mount.service" ];
    requires = [ "zfs-mount.service" ];
  };
  # Public links get an expiry date 3 months out by default (the sharer can change or remove it;
  # not enforced, and no password required). Applies to new links only. Set at every start of
  # nextcloud-setup, like the richdocuments settings (modules/collabora.nix): they live in the
  # database, not in config.php.
  systemd.services.nextcloud-setup.script = lib.mkAfter ''
    ${occ} config:app:set core shareapi_default_expire_date --value=yes
    ${occ} config:app:set core shareapi_expire_after_n_days --value=90
  '';

  systemd.services.phpfpm-nextcloud = {
    after = [ "zfs-mount.service" ];
    requires = [ "zfs-mount.service" ];
  };

  # Skipped while tank is locked, started by the unlock (modules/tank-unlock/). notify_push reads
  # config.php from the dataset too.
  tankUnlock = {
    dataUnits = lib.genAttrs [
      "nextcloud-setup"
      "nextcloud-update-db"
      "phpfpm-nextcloud"
      "nextcloud-cron"
      "nextcloud-notify_push"
      "nextcloud-notify_push_setup"
      "nextcloud-preview-generate"
    ] (_: dataDir);
    startAfterUnlock = [
      "nextcloud-setup.service"
      "phpfpm-nextcloud.service"
      "nextcloud-notify_push.service"
    ];
  };

  # Shared nginx, Let's Encrypt and firewall settings: modules/web.nix.
  services.nginx.virtualHosts.${fqdn} = {
    enableACME = true;
    forceSSL = true;
  };
}
