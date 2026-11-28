# Grafana dashboard "NAS overview": the things to check at a glance. Provisioned read-only from
# here by modules/monitoring.nix; to change it, edit this file (or export from Grafana and
# translate the panel back).
let
  prom = {
    type = "prometheus";
    uid = "prometheus";
  };
  loki = {
    type = "loki";
    uid = "loki";
  };

  target = datasource: expr: legendFormat: {
    inherit datasource expr legendFormat;
    refId = "A";
  };

  stat =
    {
      id,
      title,
      x,
      y,
      w ? 4,
      expr,
      unit ? "none",
      thresholds ? [
        {
          color = "green";
          value = null;
        }
      ],
      mappings ? [ ],
    }:
    {
      inherit id title;
      type = "stat";
      datasource = prom;
      gridPos = {
        inherit x y w;
        h = 4;
      };
      targets = [ (target prom expr "") ];
      fieldConfig.defaults = {
        inherit unit mappings;
        thresholds = {
          mode = "absolute";
          steps = thresholds;
        };
      };
      options = {
        colorMode = "background";
        graphMode = "none";
        reduceOptions.calcs = [ "lastNotNull" ];
      };
    };

  timeseries =
    {
      id,
      title,
      x,
      y,
      w ? 12,
      h ? 8,
      targets,
      unit ? "none",
    }:
    {
      inherit id title;
      type = "timeseries";
      # Each query in a panel needs its own refId: Grafana rejects the whole panel (HTTP 400)
      # when two share one.
      targets = builtins.genList (
        i: builtins.elemAt targets i // { refId = builtins.substring i 1 "ABCDEFGHIJ"; }
      ) (builtins.length targets);
      datasource = prom;
      gridPos = {
        inherit
          x
          y
          w
          h
          ;
      };
      fieldConfig.defaults = { inherit unit; };
    };

  logs =
    {
      id,
      title,
      x,
      y,
      w ? 12,
      h ? 9,
      expr,
    }:
    {
      inherit id title;
      type = "logs";
      datasource = loki;
      gridPos = {
        inherit
          x
          y
          w
          h
          ;
      };
      targets = [ (target loki expr "") ];
      options = {
        showTime = true;
        sortOrder = "Descending";
        wrapLogMessage = true;
      };
    };

  red = [
    {
      color = "green";
      value = null;
    }
    {
      color = "red";
      value = 1;
    }
  ];
in
{
  uid = "nas-overview";
  title = "NAS overview";
  tags = [ "nas" ];
  timezone = "browser";
  refresh = "1m";
  time = {
    from = "now-24h";
    to = "now";
  };
  schemaVersion = 39;
  panels = [
    # Row 1: is everything fine?
    (stat {
      id = 1;
      title = "Uptime";
      x = 0;
      y = 0;
      expr = ''time() - node_boot_time_seconds{job="node"}'';
      unit = "s";
    })
    (stat {
      id = 2;
      title = "Failed services";
      x = 4;
      y = 0;
      expr = ''count(node_systemd_unit_state{state="failed"} == 1) or vector(0)'';
      thresholds = red;
    })
    (stat {
      id = 3;
      title = "Pool tank";
      x = 8;
      y = 0;
      expr = ''zfs_pool_health{pool="tank"}'';
      thresholds = red;
      mappings = [
        {
          type = "value";
          options = {
            "0".text = "ONLINE";
            "1".text = "DEGRADED";
            "2".text = "FAULTED";
            "3".text = "OFFLINE";
            "4".text = "UNAVAIL";
            "5".text = "REMOVED";
            "6".text = "SUSPENDED";
          };
        }
      ];
    })
    (stat {
      id = 4;
      title = "tank used";
      x = 12;
      y = 0;
      expr = ''zfs_pool_allocated_bytes{pool="tank"} / zfs_pool_size_bytes{pool="tank"}'';
      unit = "percentunit";
      thresholds = [
        {
          color = "green";
          value = null;
        }
        {
          color = "orange";
          value = 0.8;
        }
        {
          color = "red";
          value = 0.9;
        }
      ];
    })
    (stat {
      id = 5;
      title = "Bad sectors (all disks)";
      x = 16;
      y = 0;
      w = 8;
      expr = ''sum(smartctl_device_attribute{attribute_name=~"Reallocated_Sector_Ct|Current_Pending_Sector|Offline_Uncorrectable",attribute_value_type="raw"}) or vector(0)'';
      thresholds = red;
    })

    # Row 2: hardware.
    (timeseries {
      id = 6;
      title = "Disk temperatures";
      x = 0;
      y = 4;
      unit = "celsius";
      targets = [
        (target prom ''smartctl_device_temperature{temperature_type="current"}'' "{{device}}")
      ];
    })
    (timeseries {
      id = 7;
      title = "Board and CPU temperatures";
      x = 12;
      y = 4;
      unit = "celsius";
      targets = [ (target prom "node_hwmon_temp_celsius" "{{chip}} {{sensor}}") ];
    })

    # Row 3: traffic and load.
    (timeseries {
      id = 8;
      title = "Network enp4s0";
      x = 0;
      y = 12;
      unit = "bps";
      targets = [
        (target prom ''rate(node_network_receive_bytes_total{device="enp4s0"}[5m]) * 8'' "in")
        (target prom ''rate(node_network_transmit_bytes_total{device="enp4s0"}[5m]) * 8'' "out")
      ];
    })
    (timeseries {
      id = 9;
      title = "CPU and memory";
      x = 12;
      y = 12;
      unit = "percentunit";
      targets = [
        (target prom ''1 - avg(rate(node_cpu_seconds_total{mode="idle"}[5m]))'' "CPU")
        (target prom "1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes" "memory")
      ];
    })

    # Row 4: logs.
    (logs {
      id = 10;
      title = "Errors (journal, priority err and worse)";
      x = 0;
      y = 20;
      expr = ''{level=~"emerg|alert|crit|err"}'';
    })
    (logs {
      id = 11;
      title = "Public IP changes";
      x = 12;
      y = 20;
      expr = ''{unit="ddns-update.service"} |~ "^IP (change|first seen):"'';
    })
  ];
}
