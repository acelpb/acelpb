# Changelog

Notable changes to the NAS and its configuration. Dates are when a change went live on the NAS,
or, for repo-only changes, when they were committed. Format based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## Unreleased

### Added

- Ad blocking for the whole home network with Blocky (`modules/pihole.nix`, native NixOS
  module), handed out as DNS server by the Proximus box. It listens on a second fixed IPv4
  address and the NAS's public IPv6, forwards to Quad9 and blocks Steven Black's list. Device
  names (`<device>.home`) and reverse lookups go to the box. Metrics and the "blocky" dashboard
  in Grafana, query log in Loki. Port 53 open to the home network only.
- Monitoring (`modules/monitoring.nix`): Prometheus with node, ZFS and SMART exporters, Loki fed
  from the systemd journal by Grafana Alloy, and Grafana at `http://acelpb.local` (home network
  only) with a "NAS overview" dashboard and "Node Exporter Full". Alloy usage reporting to
  Grafana Labs is off.
- Dynamic DNS for `local.acelpb.com` (`modules/ddns.nix`): updates the A and AAAA records through
  the GoDaddy API when the IPv6 address changes (netlink events) or the public IPv4 changes
  (checked every 15 minutes), calling GoDaddy only when an address changed.
- Nextcloud 35 on `local.acelpb.com` (`modules/nextcloud.nix`): PostgreSQL 18, Redis, nginx
  with Let's Encrypt, data on `tank/nextcloud`. Ports 80 and 443 opened.
- Fixed IPv6 suffix on `enp4s0` (networkd token), for the AAAA record of `local.acelpb.com`.
- Repo tooling, as in acelpb: `nas-nix-tools` image (`Containerfile`), `Makefile` targets
  `build-tools`, `check` and `deploy`, `prek` hooks (whitespace, `nixfmt`, `statix`, `deadnix`),
  `nixos` MCP server config.
- `README.md` and `AGENTS.md`, replacing the install handoff notes.
- MIT licence.
- `distant-secret.nix` (not in git) for the login user, SSH keys, LAN ranges, NAS address and
  disk ids, with `distant-secret.example.nix` as a template. Builds now use `path:.`, and
  `make deploy` reads the NAS address from it.

### Changed

- Hostname, Samba/NetBIOS name and flake system renamed from `nas` to `acelpb`: the NAS is now
  `acelpb.local` on the network, and deploys use `path:.#acelpb`.
- `install.sh` moved to `scripts/install.sh` and marked as reference only.
- `hardware-configuration.nix` and `disk-config.nix` moved to `hardware/generated.nix` and
  `hardware/disks.nix`, imported through `hardware/default.nix`. The Seagate mount moved from
  `shares.nix` to `hardware/disks.nix`, and `shares.nix` moved to `modules/shares.nix`.
- Nix files formatted with `nixfmt`; unused arguments and outdated comments removed.

### Changed

- NixOS 26.11 (channel `nixos-26.11`; `system.stateVersion` stays 26.05). Kernel stays on the
  6.18 LTS line, ZFS 2.4.4, Nextcloud 35, PostgreSQL 18; Blocky 0.29 to 0.37. Nextcloud no
  longer takes `adminuser`/`adminpassFile` (removed upstream; the existing admin is kept). Avahi
  publishing moved to `services.avahi.settings.publish`, same generated config.
- `make deploy` first updates nixpkgs to the latest commit of the channel (`UPDATE=0` skips it).

### Fixed

- The NAS ran under the hostname `nas`, sent by the box's DHCP reservation, instead of
  `acelpb`: networkd no longer takes the hostname from DHCP.
- The NAS ignores the DNS servers the box hands out, so it does not depend on its own Blocky.

## 2026-11-24 — First install

### Added

- NixOS 26.05 on the internal NVMe SSD, installed with nixos-anywhere and disko (1G ESP on
  `/boot`, ext4 on `/`). UGOS erased, no image kept.
- Watchdog: `it87_wdt` loaded and fed by systemd (`RuntimeWatchdogSec = 30s`), as the firmware
  leaves the IT8613E watchdog running.
- ZFS pool `tank`: encrypted mirror (`aes-256-gcm`, raw key file) of the two WD40EZRZ 4 TB disks
  from the QNAP, unlocked at boot. Scheduled scrub and trim enabled.
- `tank/data` on `/srv/data`: 1.11 TiB (about 5M files) copied from the QNAP volume with
  `rsync -aHAX`.
- Samba shares `data` and `seagate` (SMB3+, LAN only, macOS `fruit` options), discovery through
  Avahi and wsdd.
- Seagate 1 TB NTFS drive mounted on `/srv/seagate` (ntfs3, `nofail`).
- Login user and root login by SSH key only.

### Removed

- mdadm and LVM support, used only to read the QNAP volume during the migration.
