# The key of the ZFS pool "tank" is not on the NAS. After every reboot the pool stays locked
# until it is unlocked from https://unlock.acelpb.com (key in Apple Passwords, which fills in the
# form), and ntfy.sh sends a push notification every hour until then.
#
# - Boot: the pool is imported, but no key is loaded (keylocation=prompt, requestEncryptionCredentials
#   off). Everything on the SSD runs (DNS, monitoring, the unlock page). Units that need the pool's
#   data (tankUnlock.dataUnits, set by the modules that own them: Nextcloud, media) are skipped
#   while their dataset is not mounted, and the unlock starts tankUnlock.startAfterUnlock.
# - The page (tank-unlock-web) is unprivileged and sandboxed. It passes the key to a root helper
#   over a Unix socket (tank-unlock-helper@, one instance per connection), which runs
#   `zfs load-key`, `zfs mount -a` and starts the units that need the data. The helper has no mount
#   namespace of its own, so its mounts are the system's.
# - The key is 64 hex characters (keyformat=hex). A wrong key is refused by ZFS; nginx limits
#   attempts per address.
#
# On the NAS, once: the ntfy.sh topic (a long random name, the only thing that keeps others from
# reading or sending the notifications), to subscribe to in the ntfy iPhone app:
#   (umask 077; head -c 18 /dev/urandom | base64 | tr '+/' '-_' > /var/lib/secrets/ntfy-topic)
# See README "Unlocking tank" for the key itself.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  domain = config.sites.hosts.unlock.fqdn; # modules/web.nix
  pool = "tank";
  webPort = 8740;
  helperSocket = "/run/tank-unlock/helper.sock";
  zfs = config.boot.zfs.package;
  sandbox = import ../../lib/sandbox.nix;
  cfg = config.tankUnlock;

  # The scripts are plain files next to this one (helper.sh, web.py, notify.sh), so editors and
  # linters see real shell and Python. Values come from Nix through the units' environment.
  # writeShellApplication and writePython3Bin run shellcheck and flake8 at build time.
  helper = pkgs.writeShellApplication {
    name = "tank-unlock-helper";
    runtimeInputs = [
      zfs
      config.systemd.package
    ];
    text = builtins.readFile ./helper.sh;
  };

  web = pkgs.writers.writePython3Bin "tank-unlock-web" {
    flakeIgnore = [ "E501" ];
  } (builtins.readFile ./web.py);

  notify = pkgs.writeShellApplication {
    name = "tank-locked-notify";
    runtimeInputs = [ pkgs.curl ];
    text = builtins.readFile ./notify.sh;
  };
in
{
  options.tankUnlock = {
    dataUnits = lib.mkOption {
      type = lib.types.attrsOf lib.types.path;
      default = { };
      example = {
        jellyfin = "/srv/media";
      };
      description = "Services (names without .service) that need a dataset of the pool, with its mount point. They are skipped while it is not mounted.";
    };
    startAfterUnlock = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Units the unlock starts once the datasets are mounted.";
    };
  };

  config = {
    # Import the pool at boot, but load no key: there is none on the NAS.
    boot.zfs.requestEncryptionCredentials = false;

    systemd.services = lib.mkMerge [
      (lib.mapAttrs (_: mountPoint: {
        unitConfig.ConditionPathIsMountPoint = mountPoint;
      }) cfg.dataUnits)
      {
        tank-unlock-web = {
          description = "Web page to unlock the ZFS pool ${pool}";
          wantedBy = [ "multi-user.target" ];
          after = [ "network.target" ];
          environment = {
            HELPER_SOCKET = helperSocket;
            PORT = toString webPort;
          };
          serviceConfig = {
            ExecStart = lib.getExe web;
            User = "tank-unlock";
            Group = "tank-unlock";
            Restart = "always";
          }
          # It only talks HTTP on 127.0.0.1 (to nginx) and to the helper socket.
          // sandbox.strict
          // {
            RestrictAddressFamilies = [
              "AF_INET"
              "AF_UNIX"
            ];
            IPAddressAllow = "localhost";
            IPAddressDeny = "any";
          };
        };

        # No ProtectSystem, PrivateTmp and the like here: they give the service its own mount
        # namespace, and `zfs mount` would then mount the datasets for this service only.
        "tank-unlock-helper@" = {
          description = "Load the key of the ZFS pool ${pool}";
          environment = {
            POOL = pool;
            START_AFTER_UNLOCK = lib.concatStringsSep " " cfg.startAfterUnlock;
          };
          serviceConfig = {
            ExecStart = lib.getExe helper;
            StandardInput = "socket";
            StandardOutput = "socket";
            StandardError = "journal";
            # zfs talks to /dev/zfs, systemctl to systemd over a Unix socket: no network at all.
            RestrictAddressFamilies = [
              "AF_UNIX"
              "AF_NETLINK"
            ];
            IPAddressDeny = "any";
          }
          // sandbox.rootSystemWide;
        };

        # Push notification while the pool is locked: as soon as the network is up at boot (curl
        # retries for about 30 s while DNS and routes settle), then every hour (timer below). Nothing
        # is ordered after it, so boot does not wait for it.
        tank-locked-notify = {
          description = "Notify that the ZFS pool ${pool} is locked";
          unitConfig.ConditionPathIsMountPoint = "!${config.services.nextcloud.datadir}";
          wantedBy = [ "multi-user.target" ];
          wants = [ "network-online.target" ];
          after = [ "network-online.target" ];
          environment = {
            POOL = pool;
            UNLOCK_URL = "https://${domain}/";
          };
          serviceConfig = {
            Type = "oneshot";
            ExecStart = lib.getExe notify;
            LoadCredential = "topic:/var/lib/secrets/ntfy-topic";
            DynamicUser = true;
          }
          // sandbox.strict
          // {
            RestrictAddressFamilies = [
              "AF_INET"
              "AF_INET6"
            ];
          };
        };
      }
    ];

    systemd.sockets.tank-unlock-helper = {
      description = "Socket of the ZFS pool ${pool} unlock helper";
      wantedBy = [ "sockets.target" ];
      socketConfig = {
        ListenStream = helperSocket;
        SocketUser = "root";
        SocketGroup = "tank-unlock";
        SocketMode = "0660";
        Accept = true;
        MaxConnections = 4;
      };
    };

    systemd.timers.tank-locked-notify = {
      wantedBy = [ "timers.target" ];
      timerConfig.OnCalendar = "hourly"; # reminders; the first one comes from multi-user.target
    };

    users.users.tank-unlock = {
      isSystemUser = true;
      group = "tank-unlock";
    };
    users.groups.tank-unlock = { };

    # Public on purpose: a reboot while away must not wait until coming home. What is exposed is a
    # form that checks a 256-bit key. 10 attempts a minute per address, at most.
    services.nginx.appendHttpConfig = ''
      limit_req_zone $binary_remote_addr zone=tank_unlock:1m rate=10r/m;
    '';
    services.nginx.virtualHosts.${domain} = {
      enableACME = true;
      forceSSL = true;
      extraConfig = ''
        add_header Strict-Transport-Security "max-age=31536000" always;
      '';
      locations."/" = {
        proxyPass = "http://127.0.0.1:${toString webPort}";
        recommendedProxySettings = true;
        extraConfig = ''
          limit_req zone=tank_unlock burst=5 nodelay;
          client_max_body_size 1k;
          # The helper may take a few seconds (mounting, starting Nextcloud).
          proxy_read_timeout 180s;
        '';
      };
    };
  };
}
