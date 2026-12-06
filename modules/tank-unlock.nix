# The key of the ZFS pool "tank" is not on the NAS. After every reboot the pool stays locked
# until it is unlocked from https://unlock.acelpb.com (key in Apple Passwords, which fills in the
# form), and ntfy.sh sends a push notification every hour until then.
#
# - Boot: the pool is imported, but no key is loaded (keylocation=prompt, requestEncryptionCredentials
#   off). Everything on the SSD runs (DNS, monitoring, the unlock page); the Nextcloud units are
#   skipped while /srv/nextcloud is not mounted, and started by the unlock.
# - The page (tank-unlock-web) is unprivileged and sandboxed. It passes the key to a root helper
#   over a Unix socket (tank-unlock-helper@, one instance per connection), which runs
#   `zfs load-key`, `zfs mount -a` and starts the Nextcloud units. The helper has no mount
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
  domain = "unlock.acelpb.com";
  pool = "tank";
  webPort = 8740;
  helperSocket = "/run/tank-unlock/helper.sock";
  zfs = config.boot.zfs.package;

  # Units that need the pool's data. Skipped at boot while it is locked, started after the unlock.
  dataUnits = [
    "nextcloud-setup.service"
    "nextcloud-update-db.service"
    "phpfpm-nextcloud.service"
    "nextcloud-cron.service"
  ];
  startAfterUnlock = [
    "nextcloud-setup.service"
    "phpfpm-nextcloud.service"
  ];

  # Root, one instance per connection. Reads one line: "status" or "unlock <key>".
  # Answers one word: locked, unlocked, already, wrong, invalid.
  helper = pkgs.writeShellApplication {
    name = "tank-unlock-helper";
    runtimeInputs = [
      zfs
      config.systemd.package
    ];
    text = ''
      line=""
      IFS= read -r -t 10 -n 100 line || true

      keystatus() { zfs get -H -o value keystatus ${pool}; }

      case $line in
        status)
          if [ "$(keystatus)" = available ]; then echo unlocked; else echo locked; fi
          ;;
        "unlock "*)
          key=''${line#unlock }
          if [[ ! $key =~ ^[0-9a-f]{64}$ ]]; then
            echo invalid
          elif [ "$(keystatus)" = available ]; then
            echo already
          elif ! printf '%s\n' "$key" | zfs load-key -L prompt ${pool} 2>/dev/null; then
            echo "unlock attempt with a wrong key" >&2
            echo wrong
          else
            echo "${pool} unlocked" >&2
            zfs mount -a
            systemctl start --no-block ${lib.escapeShellArgs startAfterUnlock}
            echo unlocked
          fi
          ;;
        *)
          echo invalid
          ;;
      esac
    '';
  };

  web = pkgs.writers.writePython3Bin "tank-unlock-web" { flakeIgnore = [ "E501" ]; } ''
    import html
    import re
    import socket
    from http.server import BaseHTTPRequestHandler, HTTPServer
    from urllib.parse import parse_qs

    HELPER = "${helperSocket}"

    MESSAGES = {
        "locked": "The pool is locked.",
        "open": "The pool is unlocked.",
        "unlocked": "The pool is unlocked. Nextcloud is starting.",
        "already": "The pool was already unlocked.",
        "wrong": "Wrong key.",
        "invalid": "That is not a key: 64 hexadecimal characters expected.",
        "error": "The NAS did not answer. See the journal of tank-unlock-helper.",
    }

    PAGE = """<!doctype html>
    <html lang="en"><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>acelpb unlock</title>
    <style>
    body {{ font: 16px system-ui, sans-serif; max-width: 24rem; margin: 3rem auto; padding: 0 1rem; color: #222; background: #fff; }}
    input, button {{ font: inherit; width: 100%; box-sizing: border-box; padding: .6rem; margin: .3rem 0 1rem; }}
    .msg {{ padding: .6rem; background: #eef; }}
    @media (prefers-color-scheme: dark) {{ body {{ color: #eee; background: #111; }} .msg {{ background: #224; }} }}
    </style></head><body>
    <h1>acelpb</h1>
    <p class="msg">{message}</p>
    {form}
    </body></html>
    """

    FORM = """<form method="post" action="/">
    <label>User<input type="text" name="username" value="tank" autocomplete="username" readonly></label>
    <label>Key<input type="password" name="password" autocomplete="current-password" required autofocus></label>
    <button type="submit">Unlock</button>
    </form>"""


    def ask(command):
        try:
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
                s.settimeout(120)
                s.connect(HELPER)
                s.sendall(command.encode() + b"\n")
                answer = s.recv(64).decode().strip()
        except OSError:
            return "error"
        return answer if answer in MESSAGES else "error"


    class Handler(BaseHTTPRequestHandler):
        def respond(self, state):
            form = FORM if state in ("locked", "wrong", "invalid", "error") else ""
            body = PAGE.format(message=html.escape(MESSAGES[state]), form=form).encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'")
            self.send_header("Referrer-Policy", "no-referrer")
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            if self.path != "/":
                self.send_error(404)
                return
            state = ask("status")
            self.respond("open" if state == "unlocked" else state)

        def do_POST(self):
            length = int(self.headers.get("Content-Length") or 0)
            if self.path != "/" or length > 1024:
                self.send_error(400)
                return
            fields = parse_qs(self.rfile.read(length).decode(errors="replace"))
            key = re.sub(r"\s", "", fields.get("password", [""])[0]).lower()
            if not re.fullmatch(r"[0-9a-f]{64}", key):
                self.respond("invalid")
                return
            self.respond(ask("unlock " + key))

        def log_message(self, format, *args):
            # nginx logs the requests; never log anything that could contain the key.
            pass


    HTTPServer(("127.0.0.1", ${toString webPort}), Handler).serve_forever()
  '';
in
{
  # Import the pool at boot, but load no key: there is none on the NAS.
  boot.zfs.requestEncryptionCredentials = false;

  systemd.services = lib.mkMerge [
    (lib.genAttrs (map (lib.removeSuffix ".service") dataUnits) (_: {
      unitConfig.ConditionPathIsMountPoint = config.services.nextcloud.datadir;
    }))
    {
      tank-unlock-web = {
        description = "Web page to unlock the ZFS pool ${pool}";
        wantedBy = [ "multi-user.target" ];
        after = [ "network.target" ];
        serviceConfig = {
          ExecStart = lib.getExe web;
          User = "tank-unlock";
          Group = "tank-unlock";
          Restart = "always";
          # Sandboxing: it only talks HTTP on 127.0.0.1 and to the helper socket.
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateTmp = true;
          PrivateDevices = true;
          ProtectKernelTunables = true;
          ProtectKernelModules = true;
          ProtectKernelLogs = true;
          ProtectControlGroups = true;
          ProtectClock = true;
          ProtectHostname = true;
          ProtectProc = "invisible";
          ProcSubset = "pid";
          NoNewPrivileges = true;
          CapabilityBoundingSet = "";
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_UNIX"
          ];
          IPAddressAllow = "localhost";
          IPAddressDeny = "any";
          RestrictNamespaces = true;
          RestrictRealtime = true;
          RestrictSUIDSGID = true;
          LockPersonality = true;
          SystemCallArchitectures = "native";
          SystemCallFilter = [ "@system-service" ];
          UMask = "0077";
        };
      };

      # No ProtectSystem, PrivateTmp and the like here: they give the service its own mount
      # namespace, and `zfs mount` would then mount the datasets for this service only.
      "tank-unlock-helper@" = {
        description = "Load the key of the ZFS pool ${pool}";
        serviceConfig = {
          ExecStart = lib.getExe helper;
          StandardInput = "socket";
          StandardOutput = "socket";
          StandardError = "journal";
          NoNewPrivileges = true;
          RestrictAddressFamilies = [
            "AF_UNIX"
            "AF_NETLINK"
          ];
          IPAddressDeny = "any";
          RestrictRealtime = true;
          LockPersonality = true;
          SystemCallArchitectures = "native";
        };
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
        path = [ pkgs.curl ];
        # The topic goes to curl through a config file descriptor, not on the command line.
        script = ''
          topic=$(<"$CREDENTIALS_DIRECTORY/topic")
          curl -fsS --max-time 30 --retry 5 --retry-all-errors \
            -H "Title: acelpb: ${pool} is locked" \
            -H "Priority: high" \
            -H "Tags: lock" \
            -H "Click: https://${domain}/" \
            -d "The NAS restarted. Tap to unlock." \
            --config <(printf 'url = "https://ntfy.sh/%s"\n' "$topic") >/dev/null
        '';
        serviceConfig = {
          Type = "oneshot";
          LoadCredential = "topic:/var/lib/secrets/ntfy-topic";
          DynamicUser = true;
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateTmp = true;
          NoNewPrivileges = true;
          CapabilityBoundingSet = "";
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
}
