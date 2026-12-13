# Nextcloud on local.acelpb.com (sites.hosts.nextcloud, modules/web.nix), reachable from the
# internet over IPv6 only (the address comes from the static token set in configuration.nix).
# Same versions as the VPS (Nextcloud 35, PostgreSQL 18) so its data can be moved here later.
#
# Before the first deploy, on the NAS:
#   zfs create -o mountpoint=/srv/nextcloud tank/nextcloud
#
# Since NixOS 26.11, the install creates no admin account. On a fresh install, add one with
#   nextcloud-occ user:add <user> && nextcloud-occ group:adduser admin <user>
# The existing admin account on the NAS is unaffected.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.sites.hosts.nextcloud) fqdn;
  dataDir = "/srv/nextcloud"; # ZFS dataset tank/nextcloud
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

    # Apps come from Nix only, as on the VPS: the app store makes `occ upgrade` crash.
    appstoreEnable = false;
    extraAppsEnable = true;
    extraApps = {
      inherit (config.services.nextcloud.package.packages.apps) calendar contacts;
    };

    database.createLocally = true;
    config = {
      dbtype = "pgsql";
    };

    settings = {
      log_type = "file";
      default_phone_region = "BE";
      trashbin_retention_obligation = "auto, 30";
      versions_retention_obligation = "auto, 90";
    };

    phpOptions."opcache.interned_strings_buffer" = "16";
  };

  # Pin the major version: PostgreSQL data needs a manual upgrade between majors.
  services.postgresql.package = pkgs.postgresql_18;

  # The data lives on tank: never start before ZFS has mounted it. Without the mount, Nextcloud
  # stops on the missing .ocdata file instead of writing to the system disk.
  systemd.services.nextcloud-setup = {
    after = [ "zfs-mount.service" ];
    requires = [ "zfs-mount.service" ];
  };
  systemd.services.phpfpm-nextcloud = {
    after = [ "zfs-mount.service" ];
    requires = [ "zfs-mount.service" ];
  };

  # Skipped while tank is locked, started by the unlock (modules/tank-unlock/).
  tankUnlock = {
    dataUnits = lib.genAttrs [
      "nextcloud-setup"
      "nextcloud-update-db"
      "phpfpm-nextcloud"
      "nextcloud-cron"
    ] (_: dataDir);
    startAfterUnlock = [
      "nextcloud-setup.service"
      "phpfpm-nextcloud.service"
    ];
  };

  # Shared nginx, Let's Encrypt and firewall settings: modules/web.nix.
  services.nginx.virtualHosts.${fqdn} = {
    enableACME = true;
    forceSSL = true;
  };
}
