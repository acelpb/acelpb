# ACELPB v2

Acelpb homecoming. After running on soyoustart then OVH for the last 10 years I've decided to rellocate my little server home. Considering the load on the system I should pay back the hardware within 14 months. Also it gives me an occasion to play around linux.

# Hardware
I selected a UGREEN DXP4800 plus. 4 bays (I can expand), x86_64 cpu makes it easier to install packages, easy to install a custom distro on it.
I hope to keep it a 8+ years.


## Watchdog
The firmware leaves the ITE IT8613E watchdog running (about 180 s). The NAS reboots unless something feeds the watchdog. Useful if the system freezes.

Since upstream commit `88b2ab346436`, `it87_wdt` reports the watchdog as "left running by firmware", so the kernel feeds it once the module loads. That fix is also proposed for the 5.10 to 6.19 stable kernels. The config loads `it87_wdt` and lets systemd drive it with a 30 s timeout.
Verified on the default 26.05 kernel (6.18): `wdctl` shows `IT87 WDT`.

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

## Working on it

Home system is not Nix based Everything runs in a Podman container. (ensure enough RAM)

The `Makefile` targets mount `~/.ssh` read-only in the container, start an ssh-agent there and ask for the key's passphrase.

Flakes only see files that git tracks. Run `git add` on new files before you evaluate or deploy.

## Deploying

```sh
make deploy        # nixos-rebuild switch, built on the NAS, as root@$NAS
make deploy NAS=…  # if the IP changed
```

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
- Nextcloud, moved from the OVH VPS (PostgreSQL, Redis, Collabora).
- Mail for acelpb.com, hosted here, paying only for outbound sending.
- Home Assistant through the NixOS module (`extraComponents`, no add-ons).
