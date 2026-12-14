# Monitoring: Prometheus (metrics), Loki + Alloy (logs from the systemd journal) and Grafana,
# at https://grafana.acelpb.com from the home network only. Everything else listens on 127.0.0.1.
#
# grafana.acelpb.com is public DNS (A and AAAA at GoDaddy, kept on the NAS's addresses by
# modules/ddns/) so that Let's Encrypt can check it; nginx answers 403 to anyone outside the
# home network. On the LAN, Blocky answers it with the NAS's own addresses (modules/pihole.nix).
#
# Before the first deploy, on the NAS:
#   install -d -m 700 /var/lib/secrets
#   (umask 077; head -c 24 /dev/urandom | base64 > /var/lib/secrets/grafana-admin-password)
#   (umask 077; head -c 32 /dev/urandom | base64 > /var/lib/secrets/grafana-secret-key)
# The admin password is only read on Grafana's first start; change it in Grafana after that.
{
  config,
  pkgs,
  secrets,
  ...
}:
let
  host = config.sites.hosts.grafana.fqdn; # modules/web.nix
  exporters = config.services.prometheus.exporters;

  lokiUrl = "http://127.0.0.1:${toString config.services.loki.configuration.server.http_listen_port}";

  # Normalisation for services that write every line at priority info and put the level in the
  # text: Collabora ("] ERR "), notify_push ("] ERROR "), and any other that does the same
  # ("[ERR]", "level=error"). Lines with a real priority are left alone: Nextcloud (log_type
  # systemd), Jellyfin (<N> prefix, modules/media.nix) and Grafana (syslog) log natively. Lines move
  # to the journal's level names, so the "level" label (and the overview's Errors panel) sees them.
  # Each pattern is a regex inside a LogQL string inside an Alloy string, hence four backslashes
  # for one (the match stage rejects LogQL's backtick raw strings).
  levelInText = levels: ''(^\\\\[[^\\\\]]*\\\\] \\\\[|\\\\] |level=)(${levels})\\\\b'';
  relevel = level: levels: ''
    stage.match {
      selector = "{level=~\"notice|info|debug\"} |~ \"${levelInText levels}\""
      stage.static_labels {
        values = { level = "${level}" }
      }
    }
  '';

  dashboards = pkgs.linkFarm "grafana-dashboards" [
    {
      # "Node Exporter Full", grafana.com dashboard 1860, revision 46.
      name = "node-exporter-full.json";
      path = pkgs.fetchurl {
        name = "node-exporter-full-46.json";
        url = "https://grafana.com/api/dashboards/1860/revisions/46/download";
        hash = "sha256-5Y3cXcU11MkB+U2pZIvD49Wue2946Y4YW86LKJlhzqM=";
      };
    }
    {
      name = "nas-overview.json";
      path = pkgs.writeText "nas-overview.json" (builtins.toJSON (import ./monitoring-overview.nix));
    }
  ];

  alloyConfig = pkgs.writeText "config.alloy" ''
    // Systemd journal -> Loki, labelled by unit, syslog identifier and priority (level).
    loki.relabel "journal" {
      forward_to = []

      rule {
        source_labels = ["__journal__systemd_unit"]
        target_label  = "unit"
      }
      rule {
        source_labels = ["__journal_syslog_identifier"]
        target_label  = "identifier"
      }
      rule {
        source_labels = ["__journal_priority_keyword"]
        target_label  = "level"
      }
    }

    loki.source.journal "journal" {
      max_age       = "12h"
      relabel_rules = loki.relabel.journal.rules
      labels        = { host = "${config.networking.hostName}" }
      forward_to    = [loki.process.levels.receiver]
    }

    loki.process "levels" {
      forward_to = [loki.write.local.receiver]

    ${relevel "crit" "FTL|CRT|FATAL|CRITICAL|fatal|crit|critical"}
    ${relevel "err" "ERR|ERROR|error|eror"}
    ${relevel "warning" "WRN|WARN|WARNING|warn|warning"}
    }

    loki.write "local" {
      endpoint {
        url = "${lokiUrl}/loki/api/v1/push"
      }
    }
  '';
in
{
  # --- Metrics ----------------------------------------------------------------------------
  services.prometheus = {
    enable = true;
    listenAddress = "127.0.0.1";
    retentionTime = "90d";
    globalConfig.scrape_interval = "30s";

    exporters = {
      # CPU, memory, disks, network, temperatures (hwmon), ZFS ARC, systemd unit states.
      node = {
        enable = true;
        listenAddress = "127.0.0.1";
        enabledCollectors = [ "systemd" ];
      };
      # Pool health, space and errors.
      zfs = {
        enable = true;
        listenAddress = "127.0.0.1";
      };
      # SMART: temperatures, reallocated/pending sectors, power-on hours.
      smartctl = {
        enable = true;
        listenAddress = "127.0.0.1";
      };
    };

    scrapeConfigs =
      map
        (name: {
          job_name = name;
          static_configs = [ { targets = [ "127.0.0.1:${toString exporters.${name}.port}" ]; } ];
        })
        [
          "node"
          "zfs"
          "smartctl"
        ]
      ++ [
        {
          job_name = "prometheus";
          static_configs = [ { targets = [ "127.0.0.1:${toString config.services.prometheus.port}" ]; } ];
        }
      ];
  };

  # --- Logs -------------------------------------------------------------------------------
  services.loki = {
    enable = true;
    configuration = {
      auth_enabled = false;
      server = {
        http_listen_address = "127.0.0.1";
        http_listen_port = 3100;
        grpc_listen_address = "127.0.0.1";
        grpc_listen_port = 9096;
      };
      common = {
        path_prefix = "/var/lib/loki";
        replication_factor = 1;
        # For every component (ring, query scheduler, frontend). Without it Loki guesses its
        # address from an interface named eth0/en0, which the NAS does not have (enp4s0), and
        # queries hang forever while writes still work.
        instance_addr = "127.0.0.1";
        ring.kvstore.store = "inmemory";
        storage.filesystem = {
          chunks_directory = "/var/lib/loki/chunks";
          rules_directory = "/var/lib/loki/rules";
        };
      };
      schema_config.configs = [
        {
          # Must be in the past, or Loki rejects older entries (Alloy reads up to 12 hours back).
          # Never change it once Loki has data; a new schema gets a new entry instead.
          from = "2026-01-01";
          store = "tsdb";
          object_store = "filesystem";
          schema = "v13";
          index = {
            prefix = "index_";
            period = "24h";
          };
        }
      ];
      limits_config.retention_period = "90d";
      compactor = {
        working_directory = "/var/lib/loki/compactor";
        retention_enabled = true;
        delete_request_store = "filesystem";
      };
      analytics.reporting_enabled = false;
    };
  };

  # The NixOS module already gives Alloy the systemd-journal group, to read the journal.
  services.alloy = {
    enable = true;
    configPath = alloyConfig;
    # Otherwise Alloy sends a usage report to Grafana Labs every 4 hours.
    extraFlags = [ "--disable-reporting" ];
  };

  # --- Dashboards -------------------------------------------------------------------------
  services.grafana = {
    enable = true;
    settings = {
      server = {
        http_addr = "127.0.0.1";
        http_port = 3000;
        domain = host;
        root_url = "https://${host}/";
      };
      security = {
        cookie_secure = true; # the session cookie is never sent over plain HTTP
        admin_user = secrets.user;
        admin_password = "$__file{/run/credentials/grafana.service/admin-password}";
        secret_key = "$__file{/run/credentials/grafana.service/secret-key}";
      };
      users.allow_sign_up = false;
      # To the journal through syslog (/dev/log), with real priorities (error → err, warn →
      # warning). On the console it would write every line at priority info, level in the text.
      log.mode = "syslog";
      # Section [log.syslog]. Without a tag, Go's syslog names Grafana by its Nix store path.
      "log.syslog".tag = "grafana";
      analytics = {
        reporting_enabled = false;
        check_for_updates = false;
        check_for_plugin_updates = false;
      };
    };
    # Every plugin from Nix, pinned. Grafana 13 ships several of its own plugins separately; without
    # this list it downloads and updates them from grafana.com at each start, into /var/lib/grafana
    # (the module turns that off once the list is set). Nothing else can be installed.
    declarativePlugins = with pkgs.grafanaPlugins; [
      prometheus # the data sources below
      loki
      grafana-metricsdrilldown-app # Drilldown > Metrics and Logs, browsing without queries
      grafana-lokiexplore-app
      # The Canvas panel ("Blocking control" in the blocky dashboard, modules/pihole.nix). Grafana's
      # own release has it, but nixpkgs builds Grafana from source without it, and has no package:
      # the one published on grafana.com, the version that matches Grafana 13.3.
      (grafanaPlugin {
        pname = "canvas";
        version = "13.3.1";
        packages.any = {
          url = "https://grafana.com/api/plugins/canvas/versions/13.3.1/download";
          hash = "sha256-t57RJeHPBhaAGvwXFuCo0j3vk5mhF3i02+pzCBWkGQk=";
        };
      })
    ];
    provision = {
      enable = true;
      datasources.settings.datasources = [
        {
          name = "Prometheus";
          uid = "prometheus";
          type = "prometheus";
          url = "http://127.0.0.1:${toString config.services.prometheus.port}";
          isDefault = true;
        }
        {
          name = "Loki";
          uid = "loki";
          type = "loki";
          url = lokiUrl;
        }
      ];
      dashboards.settings.providers = [
        {
          name = "nas";
          options.path = dashboards;
        }
      ];
    };
  };
  # The secrets stay root-only in /var/lib/secrets; systemd hands Grafana a private copy.
  systemd.services.grafana.serviceConfig.LoadCredential = [
    "admin-password:/var/lib/secrets/grafana-admin-password"
    "secret-key:/var/lib/secrets/grafana-secret-key"
  ];

  # The old address, http://acelpb.local, only redirects. (.local names cannot get a public
  # certificate.)
  services.nginx.virtualHosts."acelpb.local".locations."/".return = "301 https://${host}$request_uri";

  # Home network only: sites.hosts.grafana in modules/web.nix.
  services.nginx.virtualHosts.${host} = {
    enableACME = true;
    forceSSL = true;
    extraConfig = ''
      add_header Strict-Transport-Security "max-age=31536000" always;
    '';
    locations."/" = {
      proxyPass = "http://127.0.0.1:${toString config.services.grafana.settings.server.http_port}";
      proxyWebsockets = true;
      recommendedProxySettings = true;
    };
  };
}
