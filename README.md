# ACELPB v2

Acelpb homecoming. After running on soyoustart then OVH for the last 10 years I've decided to rellocate my little server home. Considering the load on the system I should pay back the hardware within 14 months. Also it gives me an occasion to play around linux.

# Hardware
I selected a UGREEN DXP4800 plus. 4 bays (I can expand), x86_64 cpu makes it easier to install packages, easy to install a custom distro on it.
I hope to keep it a 8+ years.


## Watchdog
The firmware leaves the ITE IT8613E watchdog running (about 180 s). The NAS reboots unless something feeds the watchdog. Useful if the system freezes.

Since upstream commit `88b2ab346436`, `it87_wdt` reports the watchdog as "left running by firmware", so the kernel feeds it once the module loads. That fix is also proposed for the 5.10 to 6.19 stable kernels. The config loads `it87_wdt` and lets systemd drive it with a 30 s timeout.
Verified on the default 26.05 kernel (6.18): `wdctl` shows `IT87 WDT`. NixOS 26.11 stays on the 6.18 LTS line.

## Storage
Stay on the default kernel. ZFS is an out-of-tree module and may not support
`linuxPackages_latest`.

ZFS pool `tank` is a mirror of two 4TB WD disks.

- Pool options: `ashift=12`, `compression=zstd`, `atime=off`, `xattr=sa`, `acltype=posixacl`,
  `dnodesize=auto`, `normalization=formD`.
- Encryption: `aes-256-gcm` with a raw key on the system disk. The
  pool unlocks on its own at boot.
- NixOS imports the pool (`boot.zfs.extraPools`), and runs scrub and trim on a schedule.

Hopefully I backed up my key. If I had to look I would use my password manager nas.local entry.


## Shares

Samba shares are activated until I clean up the old data on the disks.
From local network `smb://acelpb.local/data`. macOS (Avahi) and Windows (wsdd) should both find the NAS on the network.

The Seagate mount uses `nofail`, so the NAS boots without it.

## Nextcloud

`https://local.acelpb.com`, reachable from the internet over IPv6 only. The NAS uses a fixed
IPv6 suffix (`network.ipv6Token` in `distant-secret.nix`), and the AAAA record points to
`<ISP prefix>` + that suffix. `modules/ddns.nix` keeps the A and AAAA records up to date through
the GoDaddy API: at once when the IPv6 address changes, and every 15 minutes for the public IPv4.
It needs a GoDaddy token (scopes `domains.domain:read` and `domains.dns:update`) in
`/var/lib/secrets/godaddy-token`, and exactly one A and one AAAA record for `local` to exist.

Every address change the NAS sees is logged, to study how often Proximus changes them:

```sh
journalctl -u ddns-update -o short-iso -g '^IP (change|first seen):'
```

Data in the ZFS dataset `tank/nextcloud` (`/srv/nextcloud`), database in PostgreSQL 18 on the
system disk. Same versions as the VPS, so its data can be moved here later.

Before the first deploy, on the NAS:

```sh
zfs create -o mountpoint=/srv/nextcloud tank/nextcloud
install -d -m 700 /var/lib/secrets
```

Since NixOS 26.11 the install creates no admin account: add one afterwards with
`nextcloud-occ user:add <user>` and `nextcloud-occ group:adduser admin <user>`.

## Monitoring

Grafana at `http://acelpb.local`, from the home network only (nginx refuses everyone else).
Prometheus keeps metrics for 90 days (CPU, memory, network, temperatures, ZFS, SMART, systemd
units), and Loki keeps the systemd journal for 90 days, shipped by Grafana Alloy. Dashboards are
provisioned from the repo: "NAS overview" (`modules/monitoring-overview.nix`) and "Node Exporter
Full" (grafana.com 1860). Only Grafana is reachable from outside the NAS; everything else listens
on 127.0.0.1.

Before the first deploy, on the NAS:

```sh
(umask 077; head -c 24 /dev/urandom | base64 > /var/lib/secrets/grafana-admin-password)
(umask 077; head -c 32 /dev/urandom | base64 > /var/lib/secrets/grafana-secret-key)
```

Log in as the login user with that password. Grafana only reads it on its first start.

## Ad blocking (Blocky)

DNS with ad blocking for the whole home network, with Blocky through its native NixOS module
(`modules/pihole.nix`). Everything is declared there: upstream (Quad9), blocklist (Steven
Black's unified hosts, refreshed every 4 hours), allowlist. Blocky keeps no state. The NAS takes
a second, fixed IPv4 address for it (`network.dnsAddress` in `distant-secret.nix`), outside the
box's DHCP pool. Port 53 is open to the home network only. The NAS itself does not use Blocky,
so its own DNS keeps working if Blocky is down.

- Stats: the "blocky" dashboard in Grafana (Prometheus metrics). Its buttons pause and resume
  blocking.
- Query log: Loki, `{unit="blocky.service"}` in Grafana Explore, kept 90 days.
- To unblock a domain for good, add it to `blocking.allowlists` and deploy.

In the Proximus box:

- DHCPv4, "Serveur(s) DNSv4": `network.dnsAddress` only. A second server would let devices
  bypass the blocking at random.
- IPv6 RA, "Serveur(s) DNSv6": the NAS's public IPv6 (ISP prefix + `network.ipv6Token`).
  Update it if the ISP prefix changes.

To bypass Blocky when the NAS is down, put the box (`network.router`) back as DNS server.

## Working on it

Home system is not Nix based Everything runs in a Podman container. (ensure enough RAM)

The `Makefile` targets mount `~/.ssh` read-only in the container, start an ssh-agent there and ask for the key's passphrase.

Flakes only see files that git tracks. Run `git add` on new files before you evaluate or deploy.

## Deploying

```sh
make deploy        # nixos-rebuild switch, built on the NAS, as root@$NAS
make deploy NAS=…  # if the IP changed
make deploy UPDATE=0  # keep flake.lock as it is
```

- Each deploy first updates nixpkgs to the latest `nixos-26.11` commit, so `flake.lock` changes.
  Commit it once the NAS runs fine; to go back, `git checkout flake.lock` and `make deploy UPDATE=0`.

- A deploy ships the working tree as git sees it, including uncommitted changes to tracked files.
- New kernel modules only load after a reboot.
- `system.stateVersion` is `26.05`. Do not change it.


## Open items

- [ ] Confirm the resilver that started at 13:01 on 2026-11-24 finished with no errors
      (`zpool status tank`), then run `zpool scrub tank`. The last rsync dry run was not checked
      before the source disk was wiped, so the scrub and spot checks are the only verification.

## Plans
- Snapshots and off-site backup with sanoid/syncoid and `zfs send`. The Seagate (1 TB) is too
  small for all of `tank`, but can hold the most important folders.
- Move the VPS Nextcloud data to local.acelpb.com, then add Collabora, notify_push, mail and
  the other apps.
- Mail for acelpb.com, hosted here, paying only for outbound sending.
- Home Assistant through the NixOS module (`extraComponents`, no add-ons).
