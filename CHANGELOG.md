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
- NixOS 26.11 (channel `nixos-26.11`; `system.stateVersion` stays 26.05). Kernel stays on the
  6.18 LTS line, ZFS 2.4.4, Nextcloud 35, PostgreSQL 18; Blocky 0.29 to 0.37. Nextcloud no
  longer takes `adminuser`/`adminpassFile` (removed upstream; the existing admin is kept). Avahi
  publishing moved to `services.avahi.settings.publish`, same generated config.
- `make deploy` first updates nixpkgs to the latest commit of the channel (`UPDATE=0` skips it).
- Boot loader: systemd-boot replaced by Limine signed with our own Secure Boot keys (sbctl,
  enrolled in the firmware), config and kernel/initrd hashes enrolled in the binary, menu editor
  off, installed at the fallback path `\EFI\BOOT\BOOTX64.EFI` only (`modules/boot.nix`). Live on
  2026-12-05; Secure Boot enforced in the firmware on 2026-12-06.
- Weekly garbage collection of generations older than 5 days (`nix.gc`).
- System SSD root encrypted with LUKS2, converted in place over SSH from a RAM-only system
  started with kexec (`ram-image/`, `make ram-image`). Unlocked over SSH into the initrd (port
  2222, own host key, IPv4 only, watchdog fed in the initrd) when the TPM refuses. TPM unlock
  bound to PCR 7 and PCR 15, with the volume key measured into PCR 15 after unlocking
  (`systemd.tpm2_measured_os=1`, as Limine is not systemd-stub). Live on 2026-12-05.
- SSD key slots redone on 2026-12-06, after the passphrase was misplaced when Secure Boot went
  on: new passphrase, a recovery key, the old passphrase wiped, the TPM key re-enrolled for
  Secure Boot on. The procedure is in the README.
- `make build-on-nas`: builds a system on the NAS without activating it.
- Boot about 75 s faster: the dead drive in bay 4, which held up device setup at every boot, was
  removed.
- Network traffic encrypted wherever possible (live on 2026-12-05): SSH keys only
  (`AuthenticationMethods publickey`, keyboard-interactive off); port 80 only redirects to HTTPS,
  unknown names refused on 443 (`modules/web.nix`); Grafana moved from `http://acelpb.local` to
  `https://grafana.acelpb.com` (Let's Encrypt, HSTS, secure cookie, home network only); DNS to
  Quad9 over TLS for the NAS (systemd-resolved) and for Blocky; time over NTS with chrony instead
  of systemd-timesyncd; LLMNR off.
- Dynamic DNS keeps several names on the NAS's addresses: `local`, `grafana` and `unlock`
  (explicit records, which override the zone's wildcard to the OVH server).
- The `tank` key leaves the NAS (`modules/tank-unlock.nix`, live on 2026-12-05): the pool stays
  locked after a reboot, ntfy.sh sends a notification at boot and every hour until it is
  unlocked from https://unlock.acelpb.com (key filled in by Apple Passwords), and the Nextcloud
  units wait for it. The page is unprivileged and sandboxed and hands the key to a root helper
  over a socket; nginx limits attempts. The key file is gone from the SSD.

- Scripts moved out of the Nix files into their own files, for editors and linters:
  `modules/tank-unlock/` (`helper.sh`, `web.py`, `notify.sh`) and `modules/ddns/` (`update.sh`,
  `watch.sh`). Nix passes them their values through the units' environment.
- Our own services sandboxed from shared sets in `lib/sandbox.nix` (exposure by
  `systemd-analyze security`, before → after): `ddns-update` 5.2 → 1.1, `tank-locked-notify`
  5.2 → 1.1, `tank-unlock-web` 1.4 → 0.9, `ddns-watch` 8.0 → 0.7. `ddns-watch` no longer runs as
  root: it writes to a file and `ddns-update.path` starts the update. The unlock page answers
  each request in its own thread with a 15 s timeout and rejects a bad `Content-Length`;
  `ddns-update` accepts only an id-shaped record id from GoDaddy. The root unlock helper keeps
  its capabilities and the system's mounts, with the options that do not take those away. Not
  deployed yet.

### Removed

- Samba and wsdd: no longer used. Avahi stays, for `acelpb.local`, and moved to
  `configuration.nix`.

### Fixed

- `ddns-update` ran about 80 times an hour instead of every 15 minutes: each router
  advertisement renews the IPv6 address's lifetimes and the kernel reports the address again.
  `ddns-watch` now signals only a different address line (new address, flags, deletion), and
  `ddns-update` writes its last-seen address files only when an address changes. Not deployed
  yet.
- PostgreSQL collation version mismatch after the 26.11 upgrade (glibc 2.42 to 2.44): indexes
  rebuilt and collation versions refreshed on all databases (2026-12-05).
- The NAS ran under the hostname `nas`, sent by the box's DHCP reservation, instead of
  `acelpb`: networkd no longer takes the hostname from DHCP.
- The NAS ignores the DNS servers the box hands out, so it does not depend on its own Blocky.
- It still took its own Blocky as DNS server from DHCPv6: now ignored too.
- `ddns-update` failed at every boot: it ran before the NAS had an IPv4 route (DHCPv4 took
  ~12 s) and while its IPv6 address was still tentative. IPv4 on `enp4s0` is now fixed (the
  address the box reserves, with the box as gateway, no DHCPv4), and a tentative IPv6 address
  is no longer an error (2026-12-06).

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
